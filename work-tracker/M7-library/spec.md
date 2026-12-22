# M7 spec: library, ingest and preflight (`PresenterLibrary`)

Planner, 2026-12-22. Labels: **verified** = I ran a probe or read the SDK header or the deciding code; **documented** = the vendor's page, fetched 2026-12-22; **reasoned** = inferred; **not verified** = open. Probes were small programs in a temporary folder (macOS 26.7, SDK 27.0, Swift 6.4): no window, no permission prompt.

## Goal and non-goals

Goal: give the library a file from a speaker's stick and get a safe local copy, thumbnails, a safe-mode copy and a badge, off the main thread, whatever the file contains.

| Not here | Goes to |
|---|---|
| Safe-mode export and thumbnails of PPTX and Keynote decks, speaker notes from PPTX | M5, M6 (after S2, S3, S6). They use `PPTXInspector` and the manifest below |
| Keynote's open warnings, PowerPoint's dialogs | M5, M6 |
| 50 MB PPTX in under 30 s including thumbnails | M6; here only the file checks are timed |
| Drag and drop, file panel, permission prompt for removable volumes, showing badges | M8, which calls `importFile` |
| Font install, transcode to H.264 | Wait, as follow-up issues. Both change things for the user (system fonts, a second video file) and need UI. No unit here |
| HTML items | Phase 2; refused at import |

## Current behaviour (verified in code)

- `PresenterLibrary` is an empty scaffold depending on `PresenterCore`.
- `OwnPlayerFactory` accepts a path relative to `libraryRoot`, without `..`, whose every step stays in the root after links are followed.
- `ShowDraft.recover` goes to safe mode only if `item.safeMode != nil`. Without it a failed deck leaves the stage and a failed loop goes black.
- `Show` requires item ids to be unique across loop, situational and queue, and says ingest must ensure it.
- `SafeModeManifest` is internal and only `Decodable`. A folder without a manifest plays its images in folder order; unreadable ones are black.
- `PagedPlayer.pdf/.images` and `VideoPlayer` offer `preload()` (typed error), `slideCount`, `notes(for:)` and `image(for:maxPixelSize:)` without a window. `stop()` answers waiting `image` calls with nil.

## Design

| Decision | Reason | Rejected |
|---|---|---|
| **No change in `PresenterCore`** | `PreflightResult(status, issues: [String])` holds the badge and its texts; ids and severities stay in the library's record. Snapshots are untouched | Structured issues in the core |
| A library entry has its own `LibraryID`; `makeItem()` gives a **new `ItemID` each time** | The same video may be the loop and also be queued | Reusing one id: breaks the `Show` rule |
| One folder and one `item.json` per entry; no central index file. The index is a scan at open | One rename commits an import, and two files can never disagree | Database or single index |
| `PresenterLibrary` depends on `PresenterPlayers` and draws through the players' public API | What is checked is what will play; no second PDF or image renderer | Copying the renderers |
| `SafeModeManifest` stays in `PresenterPlayers`, made `public` and `Codable`. **Version 1 unchanged.** M7 owns the format | Smallest change; a new field needs either an optional field or version 2 | Moving it to the core |
| An import commits after the copy; checks and assets follow as a repeatable second stage | The item is usable at once, and a crash costs only repeatable work | Commit after everything |
| Own ZIP reader; `Compression` inflates, `zlib`'s `crc32` checks, `XMLParser` parses | All in the macOS SDK, bounded in memory, nothing unpacked to names chosen by the archive | `/usr/bin/unzip` or `ditto`: a process per read, limits hard to enforce, writes attacker-chosen names. Third-party package: needs the owner |

### Safe-mode copy per kind

| Kind | Safe-mode copy | Reason |
|---|---|---|
| PDF | One JPEG per page (quality 0.9, fitted into 3840 × 3840) and a manifest with notes | A page slower than 5 s, or a PDFKit failure, would otherwise end the talk. Measured on a simple page: 26 ms and 1.5 MB |
| Images | None made: `safeMode.directory` **is the content folder** | The images already are the slides. The primary player fails on an unreadable start image; safe mode shows black and goes on. No disk used |
| Video | One still of the first frame, as a one-slide manifest | If the video fails, the audience sees its picture, not black |
| PPTX, Keynote | Nil until M5, M6 | Needs the engines |

The PDF copy depends on `pdfNotes`: drawn with the wrong setting it would show speaker notes to the audience. **So `pdfNotes` is changed only through `Library.setPDFNotes`**, which clears `safeMode` first and then makes a new copy.

### Layout on disk

```
<root>/                              folders 0700, files 0600
  library.json                       {"version":1}
  library.lock                       flock, held while the library is open
  staging/<uuid>/                    work in progress; emptied at open
  items/<LIBRARY-UUID>/
    item.json                        the record; replaced atomically
    deck-<first 8 of uuid>.<ext>     file kinds (.pptx, .pdf, .mov ...)
    deck-<first 8 of uuid>/          images, also a single one (C7): 0001.jpg, 0002.png ...
    deck-<first 8 of uuid>.key/      a Keynote package folder, inner names kept
    assets-<n>/safe/                 manifest.json, 0001.jpg ...
    assets-<n>/thumbs/               0001.jpg ... longest side 480
```

- Source names never reach the disk, except inside a Keynote package. The deck name differs per entry because an engine may address documents by name (reasoned).
- Images are numbered in the order `ImagePageSource` would show them (`localizedStandardCompare`, then `<`), so the order is kept.
- `Item.libraryPath` = `items/<uuid>/deck-…`; `SafeModeAssets.directory` = `items/<uuid>/assets-<n>/safe`, or the content folder for images. Both pass the factory's check.
- New assets get a new `<n>`. The old folder is deleted at the next open, because a player may still be reading it.

**Record** (`LibraryRecord`, JSON, sorted keys): `version: 1`, `id`, `title`, `kind`, `source` (path and checksum), `content` (path in the item folder), `byteCount`, `importedAt`, `pdfNotes?`, `slideCount?`, `assets?` (`generation`, `safe: "none" | "content" | "folder"`, `safeSlideCount`, `thumbnailCount`), `report`, `processing: "waiting" | "done" | "interrupted"`, `attempts`.

**Versioning:** read the version alone first, as `ShowSnapshot` does. New fields are optional within version 1. A higher `library.json` version refuses to open. A record that is damaged, newer, or names a path outside its folder is left untouched, not listed, and reported in `problems`. A future version 2 migrates record by record at open, writing atomically.

**Checksum:** SHA-256 of the bytes written, as `sha256:<hex>`. For folders: SHA-256 over, per file in stored order, `<stored relative path>\0<file hash>\n`.

## Import pipeline

`importFile` runs steps 1 to 5 and returns; steps 6 to 8 run later in the library's own queue. Copies run one at a time, and so do checks; one copy and one check may overlap.

1. **Look.** Refuse a symbolic link, a Finder alias, anything not a regular file or folder, an unsupported type, a source inside the library, or a size over the limit. Kind comes from the extension, see below.
2. **Room.** Free space (`volumeAvailableCapacityForImportantUsage`) must be at least source size plus 2 GB.
3. **Copy** into `staging/<uuid>/` in 1 MB pieces, hashing the same bytes. Resolve the parent folder once, then open with `O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC` and check with `fstat` that it is a regular file. Destination: `O_CREAT | O_EXCL | O_NOFOLLOW`. Never copy more than the size seen at the start; look at the whole source again at the end and compare names, sizes and times (C7). Permissions and extended attributes are not copied.
4. **Duplicate?** If an entry has the checksum **and the kind** (C10), delete the staging folder and return `.duplicate(entry)`.
5. **Commit.** Write `item.json` into the staging folder, `fsync` files and folder, then `renamex_np(…, RENAME_EXCL)` to `items/<uuid>`. Steps 4 and 5 run in the actor without suspension, so two imports of one file cannot both commit.
6. **Process.** Save `attempts + 1`, then check the file and make assets in a new staging folder.
7. **Publish.** Rename that folder to `assets-<n>`, then replace `item.json` (`done`, `attempts` 0).
8. Every change is sent to `changes()`.

| Event | Result |
|---|---|
| Cancelled, source gone, read error, disk full, or quit in steps 1 to 5 | Typed error, staging folder deleted, no entry |
| Crash or power cut in steps 1 to 5 | Leftovers in `staging/` are deleted at next open |
| No byte copied for 30 s | `.sourceStalled`. The blocked thread is abandoned; when it wakes it sees its cancel flag, closes its files and stops |
| Cancelled in steps 6 to 7 | Entry stays, `interrupted`, `attempts` back to the earlier value |
| Crash in steps 6 to 7 | Entry stays `waiting`. `resumeUnfinished()` retries it. At `attempts >= 2` it is not retried: red `check.crashed` |
| Disk full in steps 6 to 7 | Entry stays, `done`, without assets, amber `assets.missing` |

`resumeUnfinished()` is an explicit call: after a crash in a live show, M9 restores the stage first and does not run into the same bad file.

**Kinds by extension:** powerpoint `pptx ppsx pptm ppsm ppt pps`; keynote `key` (file or folder); `pdf`; images: any type ImageIO reads, or a folder with such files at its top level (others and links skipped); video: any `UTType.movie`, except `wmv asf mkv webm flv`, which are refused with advice to convert.

**Title:** file name without extension, NFC, control and bidirectional-override characters removed, at most 200 characters; if empty, "Untitled".

## Public API

```swift
public struct LibraryID: Hashable, Codable, Sendable { public let rawValue: UUID; public init(_ rawValue: UUID = UUID()) }

public enum IssueSeverity: String, Codable, Sendable { case note, amber, red }
public struct PreflightIssue: Codable, Equatable, Sendable {
    public var id: String            // from the catalogue, e.g. "pptx.font-missing"
    public var severity: IssueSeverity
    public var text: String          // finished English sentence for the operator
    public var slides: [Int]         // 1-based; empty: the whole file
}
public struct PreflightReport: Codable, Equatable, Sendable {
    public var issues: [PreflightIssue]
    public var isComplete: Bool      // false: not checked yet, or only partly checkable (Keynote)
    public var result: PreflightResult { get }   // the badge rule
}

public struct LibraryEntry: Identifiable, Equatable, Sendable {
    public enum Processing: Equatable, Sendable { case waiting, running(Double), done, interrupted }
    public let id: LibraryID
    public var title: String
    public let kind: ItemKind
    public let source: SourceFile
    public let libraryPath: String
    public var safeMode: SafeModeAssets?
    public var pdfNotes: PDFNotesPlacement?
    public var report: PreflightReport
    public var processing: Processing
    public var slideCount: Int?
    public var thumbnailCount: Int
    public let byteCount: Int64
    public let importedAt: Date
    public func makeItem() -> Item               // new ItemID each time
    public func refresh(_ item: Item) -> Item?   // nil if libraryPath differs; sets safeMode, preflight, pdfNotes only
}

public enum ImportOutcome: Equatable, Sendable { case added(LibraryEntry), duplicate(LibraryEntry) }
public enum ImportError: Error, Equatable, Sendable {
    case isLink, unsupportedType(advice: String?), nothingToImport, insideLibrary, tooLarge(limit: Int64), tooManyFiles
    case notEnoughSpace(needed: Int64), sourceMissing, sourceUnreadable, sourceStalled, changedWhileCopying
    case libraryNotWritable, cancelled
    public var reason: String { get }            // for the operator; no path
}
public enum LibraryError: Error, Equatable, Sendable { case inUse, notWritable, newerVersion(Int), damaged, unknownEntry }
public enum LibraryChange: Equatable, Sendable { case changed(LibraryEntry), removed(LibraryID) }

public actor Library {
    public static func defaultRoot() throws -> URL    // Application Support/Presenter/Library
    public static func open(root: URL) async throws(LibraryError) -> Library
    public nonisolated let root: URL                  // give this to OwnPlayerFactory
    public var entries: [LibraryEntry] { get }        // newest first
    public var problems: [String] { get }             // folder names of records that could not be read
    public func changes() -> AsyncStream<LibraryChange>   // one stream per call; subscribe, then read `entries`
    public func importFile(at url: URL, progress: @escaping @Sendable (Double) -> Void) async throws(ImportError) -> ImportOutcome
    public func rename(_ id: LibraryID, to title: String) throws(LibraryError)
    public func setPDFNotes(_ notes: PDFNotesPlacement?, for id: LibraryID) throws(LibraryError)
    public func recheck(_ id: LibraryID) throws(LibraryError)
    public func cancelProcessing(_ id: LibraryID)
    public func resumeUnfinished()
    public func remove(_ id: LibraryID) async throws(LibraryError)
    public nonisolated func thumbnailURL(_ entry: LibraryEntry, slide: Int) -> URL?
    public func close() async                         // cancels, waits at most 2 s, releases the lock
}

public struct PPTXOutline: Equatable, Sendable {
    public struct Video: Equatable, Sendable {
        public var part: String?     // embedded part; nil if linked
        public var rect: CGRect?     // fractions of the slide, origin top left (as in the manifest); nil: unknown
        public var isRotated: Bool
    }
    public struct Slide: Equatable, Sendable { public var isHidden: Bool; public var videos: [Video] }
    public var slides: [Slide]       // in show order
}
public enum PPTXInspector { public static func outline(of url: URL) async throws -> PPTXOutline }
```

**For M8 and M9 (C10):** right after `open`, and before the stage starts, map every item of a restored show through `refresh` with the entry of the same `libraryPath`; a saved item may name an asset folder that `open` has deleted. Keep reading each `changes()` stream.
**For M8:** on `.changed(entry)`, map every item of the show through `entry.refresh`, and send one `.showEdited` if something differs. Path, kind and `pdfNotes` decide whether the coordinator keeps a preload (verified), so a new badge does not discard it. Before `remove`, check that no item of the show has the entry's `libraryPath`; the library does not know the show. Open one `Library` per app run.
**For M9:** order at launch is open, restore the show, start the stage, then `resumeUnfinished()`. If `open` throws, build `OwnPlayerFactory` with the same root anyway: playing needs no lock.

## Concurrency (Swift 6)

- `Library` is an actor with a `DispatchSerialQueue` executor (as M4's page sources), quality of service `.utility`. It does only small file work: records, renames, scan.
- Copying, ZIP and XML run on their own utility queues through `runBlocking(stall:)`: one continuation, resumed once under an `OSAllocatedUnfairLock` (`Mutex` needs macOS 15), a cancel flag read between pieces, and a time of last progress for the watchdog.
- `withDeadline(seconds:)` does the same for AVFoundation and player calls: when time is up the caller goes on and the late answer is dropped. A structured task group must not be used, since it would wait for the hung child.
- After 3 abandoned threads in one run, new checks end with red `check.timeout` without starting.
- Players live on the main actor, but drawing does not. Pages are requested one at a time, and JPEGs are written off the main actor. Goal: the main actor is never held over 50 ms during a 100-page import; the test allows 250 ms and asserts that no file is written on the main thread (C13).
- Entry progress is sent at most 4 times a second.

## Preflight

**Badge rule:** any red issue gives red; else any amber gives amber; else green if `isComplete`; else `unchecked`. Notes never change the colour. Texts are ordered red, amber, note. Red means "will probably not play", amber "will play, but look at it". Green means the file checks passed, **not** that PowerPoint has opened the deck.

"Fixture" = a generated test file proves it. No row is verified against real speaker decks.

| Id | Severity | Text (slide numbers are appended where known) | Detected by | Proof |
|---|---|---|---|---|
| `file.damaged` | red | The file is damaged or is not what its name says. For a PPTX: The deck is damaged or was saved in an unusual way. Open it in PowerPoint and save it again. (C9) | First bytes, ZIP structure, player error | fixture |
| `file.password` | red | The file needs a password. Ask the speaker for an unlocked copy. | PDF: player error | fixture |
| `check.timeout` | red | Checking this file took too long. Test it before the show. | Deadline | fake |
| `check.crashed` | red | Checking this file stopped the app twice. Do not use it without a test. | `attempts` | fixture |
| `assets.missing` | amber | There is no safe-mode copy, so nothing takes over if this item fails. | Limit reached or disk full (PDF, video) | fixture |
| `page.slow` | amber | Some slides take over 2 seconds to draw. | Time per page | fake |
| `page.unreadable` | red if all, else amber | Some slides cannot be read and will be black. | `image(for:)` is nil | fixture |
| `pdf.wide` | amber | The pages are very wide and may show speaker notes. Choose where the notes are. | Over half of the pages at least 2.3 : 1 and `pdfNotes` nil | fixture |
| `pdf.blank` | amber | Every page is white. The file may be damaged. | All thumbnails white | fixture |
| `pdf.comments` | note | Comments in the PDF are shown only as speaker notes. | `notes(for:)` with `pdfNotes` nil | fixture |
| `pdf.media` | amber | Video, sound or other media on these pages will not play. Show it as a separate item. | Media annotations and actions in the page dictionaries (issue 62) | fixture |
| `pdf.scripts` | note | Buttons or animations that need a script or another program will not work. | JavaScript actions and launches of other files on a page | fixture |
| `pdf.partly-checked` | amber | This PDF is too complex to be checked fully for video and sound. Test it before the show. | The scan did not look at everything: a limit, or the file does not open; `isComplete` false | fixture |
| `image.truncated` | amber | An image is incomplete and may be partly grey. | File structure, see API facts. A cut TIFF or GIF is `file.damaged` (C8) | fixture |
| `image.huge` | amber | An image is very large and may appear late. | Over 100 megapixels (the player refuses over 200) | header fixture |
| `image.animated` | amber | Only the first picture of an animated image is shown. | `CGImageSourceGetCount > 1` | fixture |
| `video.unplayable` | red | This video cannot be played. Convert it to H.264 (MP4). | Not playable, no enabled video track, no duration | fixture |
| `video.reference` | red | This video is only a link to another file. Ask for the full video. | A track with `isSelfContained` false | fixture |
| `video.protected` | red | This video is copy-protected and cannot be shown. | `hasProtectedContent` | not verified |
| `video.sound-unplayable` | amber | The sound of this video cannot be played on this Mac. | There are enabled sound tracks and none is `isDecodable` | fixture; WMA in `.mov` and TrueHD in `.mp4` measured, 0 samples decode |
| `video.truncated` | red | The video is incomplete and will stop early. | A top-level box ends after the end of the file | fixture |
| `video.sound-first` | amber | The sound starts before the picture; that part will not be heard. | First frame over 0.1 s after the sound | fixture |
| `video.heavy` | amber | This Mac may not play this video smoothly. | Over 4096 × 2304, over 60 frames a second, or no hardware decoder and over 1920 × 1080 | logic only |
| `video.hevc` | note | The video uses HEVC. It plays here but may not on other computers. | Format `hvc1` in a playable video. A `hev1` file is not playable on macOS 26.7 and gives `video.unplayable` (C8) | fixture |
| `pptx.locked-or-old` | red | The deck has a password or is an old file with a new name. Ask for an unlocked .pptx. | OLE header (`D0CF11E0`) in a `.pptx`-type file | header fixture |
| `pptx.old-format` | amber | Old .ppt files cannot be checked. Save it as .pptx. | OLE header in `.ppt`, `.pps` | header fixture |
| `pptx.suspicious` | red | The deck is built in an unusual way and was not checked. Open it in PowerPoint and save it again. (C9) | A ZIP, XML or path rule below is broken | fixture |
| `pptx.partly-checked` (C11) | amber | The deck is too large to be checked fully. Test it before the show. | A size limit for XML, slides, or the time or number of embedded videos is reached; `isComplete` false | fixture |
| `pptx.partly-checked` | amber | A video in this deck could not be checked in time, so the videos after it were not checked. | A video check takes too long or a video's extraction stalls, and there are videos after it: they are not started. The slides are theirs; `isComplete` false | fixture |
| `pptx.empty` | red | The deck has no visible slides. | Outline | fixture |
| `pptx.font-missing` | amber | These fonts are missing and text may shift: … | Neither installed, with PowerPoint, nor embedded | fixture, fake catalogue |
| `pptx.font-embedded` | note | These fonts come from the deck itself: … | `embeddedFontLst`, not installed | fixture |
| `pptx.media-linked` | red for video and audio, amber for images | Some media are not in the file and will not play. Ask for the deck with media included. | Relationship type video, audio, media or image with `TargetMode="External"`; a video whose part is missing (C14) | fixture |
| `pptx.media-linked` | amber | Some sounds or pictures are missing from the file. Ask for the deck with media included. | A shape on a slide uses a picture or sound (`blip`, `snd`, `audioFile`, `wavAudioFile`, a sound's `media`) whose internal target is not in the archive. A relationship that no shape uses is not looked at | fixture |
| `pptx.links` | amber | The deck is linked to other files and PowerPoint may ask to update them. | External relationship of any other type, except `hyperlink` | fixture |
| `pptx.macros` | amber | The deck contains macros and PowerPoint may ask about them. | `vbaProject.bin` or `activeX` part | fixture |
| `pptx.video-format` | red | A video or sound in the deck does not play on a Mac. Ask for MP4 (H.264, AAC). (C14) | Embedded `.wmv`, `.asf`, `.wma`, or ASF header | fixture |
| `pptx.video` | as found | On slide N: … | Embedded video through the video checks | fixture |
| `pptx.video-unchecked` | amber | On slide N: this video's format cannot be checked here and may not play; convert it to MP4. | An embedded video whose extension is not one of `mp4 m4v mov avi mpg mpeg 3gp 3g2`; `isComplete` false | fixture |
| `pptx.many-videos` | amber | In safe mode only 8 videos on a slide are played. | Over 8 on one slide | fixture |
| `pptx.hidden` | note | N hidden slides are skipped. | `show="0"` | fixture |
| `keynote.unchecked` | note | Keynote decks can only be checked by Keynote. | Always; `isComplete` false | fixture |

**Hidden slides:** a `pptx.*` issue that concerns hidden slides alone is amber at most and says so ("On hidden slide N: …", or "The slide is hidden." after the text). It is not left out, as a hidden slide can be jumped to. `pptx.media-linked` is red only for a video or sound of a slide that is shown, or one that no slide can be named for.

**Not detected:** a cut MPEG-TS video, a cut MPEG program stream (`.mpg`, `.mpeg`), DTS or MP2 sound in an `.mp4` (AVFoundation lists no sound track), unusual colour or bit depth (C8), a PDF whose damaged page tree gives some blank pages, a PDF's document-level scripts, video that an exporter turned into a still picture, notes above or below a slide, damage inside a video whose structure is intact, fonts used only in charts or diagrams.

### How a PPTX is read

1. Find the main part through `_rels/.rels`, then the slides in `sldIdLst` order through the relationships. Never by file name.
2. Compare element and relationship types by local name or last path component: Strict files use other namespace addresses.
3. Skip everything inside `mc:Fallback`, which repeats the content of `mc:Choice`.
4. Fonts: `latin`, `ea`, `cs`, `sym` and `buFont` typefaces in the slides, the layouts and masters they use, and the major and minor fonts of the theme. Names starting with `+` point to the theme. The theme's per-script `font` list is ignored, and so are the placeholder names in C11.
5. Videos: a `pic` with `videoFile` or `media` in its properties; both may name the same file, so count one per picture. Position from `xfrm` through all parent groups (`off`, `ext`, `chOff`, `chExt`), divided by `sldSz`. A zero group size or a missing `xfrm` gives nil.
6. An embedded video is written to `staging/<uuid>/` under **our** name and an extension from a fixed list, checked, and deleted before the next one.

**Font present** if CoreText finds it as a family or as a display name ("Helvetica Neue Light" is found only by display name, verified), or if it is a family or full name in any language of an installed font's `name` table ("ＭＳ Ｐゴシック", "宋体"; CoreText gives the English names only, verified), or if PowerPoint brings it. PowerPoint's fonts are in `Contents/Resources/DFonts` of the app: Calibri and Aptos are there but **not** visible to CoreText (verified). Without this step nearly every deck would be amber. The list is read once per run. If PowerPoint is not installed, use CoreText only. Never read Office's group container for cloud fonts, since that may ask for permission (reasoned); such a font shows as missing.

## Limits

One `LibraryLimits` struct, injectable in tests. Numbers are reasoned unless a measurement is named.

| Limit | Value | Reason |
|---|---|---|
| File size | video 50 GB, PPTX and Keynote 4 GB, PDF 2 GB, one image 1 GB, image folder 10 GB | Above any real talk; stops a full disk |
| Files in a folder; package depth | 5,000; 8 | Absurd counts |
| Space kept free | 2 GB, checked again before each asset file | macOS and the show state need room |
| Copy stall | 30 s | A sleeping disk wakes well before |
| Slides or pages | 2,000 | Above it: amber `assets.missing`, thumbnails for the first 2,000 |
| Annotations of a PDF looked at; time of that scan | 100,000 (counting repeats); 10 s | Then amber `pdf.partly-checked` (issue 62) |
| Assets per entry | 4 GB | About 2,600 pages at the measured 1.5 MB |
| Drawing one page; opening a file | 20 s; 30 s | Four times the player's own 5 s |
| All PPTX checks without embedded videos | 60 s | |
| ZIP entries; central directory | 20,000; 16 MB | |
| One XML part; all XML read | 32 MB; **128 MB** (C11) | 2,000 slides are 25 MB; 470 MB took 37 s and up to 500 MB of memory (measured, U7) |
| Elements per part; nesting | 5 million; 256 | |
| Embedded video written out | 4 GB each, one at a time, free-space rule applies; at most 50 per deck and 300 s together (C14) | One deck must not hold up the queue |
| ZIP entry name (C9); XML attributes, namespaces, relationships, fonts (C11) | as in `ZipReader` and `LibraryLimits` | Measured or reasoned in the U4 and U7 reports |
| Declared unpacked size of the archive | red above 20 GB, or above 1 GB and 200 times the file size | PowerPoint would unpack it even though we do not |

**Rules for the ZIP reader and parser (checked by the security review):**

- Trust the central directory only. Refuse: several disks, encryption, methods other than 0 and 8, two names equal when compared without case, names with `..`, a leading `/`, a backslash or NUL, any offset or length outside the file, a local header whose name differs. Also (C9): names that are not UTF-8 or over 1,024 bytes, links, bytes before or after the archive's own structures at its end.
- All offset arithmetic uses overflow-checked `UInt64`. ZIP64 is supported.
- Count bytes **as they are inflated** and stop at the smaller of declared size and limit; the declared size is never used to reserve memory. Then compare size and CRC.
- Read with `FileHandle` or `pread`, not a memory map: a mapped file on a failing disk can crash the process.
- Any DOCTYPE is refused before parsing (C11), and any entity declaration stops the parse. `shouldResolveExternalEntities` stays false.
- A relationship target is resolved in memory and must name an entry of the archive. No archive name ever becomes a path on disk.
- No `!`, `try!`, unchecked `Int(_:)` of a parsed number, or recursion over file content.

**Logs** carry entry ids and issue ids only, never titles, names or paths.

## API facts

| Fact | Label |
|---|---|
| `InputFilter(.decompress, using: .zlib)` reads the raw deflate data of a ZIP made by `/usr/bin/zip`; a cut stream throws `invalidData` | verified (probe) |
| `import zlib` works in Swift 6 without a dependency; its `crc32` matches the ZIP's | verified (probe package, `swift test`, target macOS 14) |
| Apple's SDK has no public ZIP container reader: `Compression` handles streams, `AppleArchive` its own format | reasoned from the headers present |
| `XMLParser`: nested entity bombs stop with error 111; a flat one (100 KB × 20,000) is **accepted** and took 1 s; `abortParsing()` in the declaration callback stops both at once; external entities are not loaded | verified (probe) |
| ImageIO reports "complete" for cut PNG, JPEG, HEIC, TIFF, GIF and BMP files. Cut TIFF and GIF give no picture; the others do | verified (probe) |
| Cut files are found by structure: PNG without `IEND` at its end; JPEG without `FFD9` after the first scan header; HEIC with a box past the end; BMP by the size in its header | verified (probe). WebP by its RIFF size: not verified |
| A cut MOV or MP4 shows as a box past the end of the file | reasoned (same format as HEIC); U5 tests it |
| `flock` on a second descriptor in the same process fails with `EWOULDBLOCK`; `O_NOFOLLOW` refuses a link; a FIFO opened with `O_NONBLOCK` does not hang and `fstat` tells | verified (probe) |
| `O_NOFOLLOW_ANY` refuses a link anywhere in the path, `/var` included, with `ELOOP`; so resolve the parent folder with `realpath` first | verified (probe) |
| Reading the 167 font families in PowerPoint's folder takes 0.14 s; fonts that macOS could download but has not are not matched | verified (probe) |
| "Windows Media files (.wmv, .wma) aren't supported on PowerPoint for macOS"; H.264 with AAC is recommended; HEVC is not mentioned | documented (Microsoft, "Video and audio file formats supported in PowerPoint") |
| PowerPoint for Mac can embed fonts (Microsoft 365, 2021, 2024). That it shows fonts embedded on Windows is not stated in the text | documented / not verified |
| `VTIsHardwareDecodeSupported` is available from macOS 10.13 | verified (header) |

## Edge cases

| Case | Behaviour |
|---|---|
| Same deck wanted twice in the queue | `.duplicate(entry)`; `makeItem()` again gives a second item |
| Same file under another name | Duplicate; the first title stays. With an extension of another kind: a new entry (C10) |
| Import cancelled just after the commit | `.added` is returned; no undo |
| Name in NFD, with emoji, right-to-left marks or 255 bytes | Only the title is affected |
| Two names in a Keynote package that collide on this disk | `O_EXCL` fails: `.sourceUnreadable`, nothing kept |
| Link inside an image folder; inside a Keynote package | Skipped; whole import refused with `.isLink` |
| PPTX with linked video next to it on the stick | Only the deck is copied; red `pptx.media-linked` |
| `setPDFNotes` or `recheck` during processing | The running job is cancelled and a new one queued |
| `remove` during processing | Job cancelled, folder renamed into `staging/`, then deleted |
| Second app instance | `open` throws `.inUse` |
| Item folder without `item.json` | Kept, listed in `problems` |

## Risks

1. **A file that crashes PDFKit, ImageIO or AVFoundation crashes the app, possibly during a show.** Swift cannot catch that, and the same goes for memory used inside those frameworks. The two-attempt rule prevents a crash loop, not the first crash. The real fix is a separate helper process: open an issue before M10. Until then, advise finishing imports before the show.
2. **False alarms make the badge worthless.** Fonts are the likeliest cause. Tune with 10 real decks before M8 relies on it.
3. **Quarantine is dropped with the extended attributes.** PowerPoint may therefore treat a stranger's deck as local. Whether it uses the mark on macOS is not verified. For the security review and S3.
4. A PDF import takes disk space: about 150 MB per 100 pages at the measured size.
5. Checks share the Mac with a running show. Utility priority should be enough; not measured.

## Units of work

Branches `feat/m7-<n>-<name>`, one pull request each. `lib` = `Packages/PresenterLibrary`; new files go under its `Sources/PresenterLibrary/` and `Tests/PresenterLibraryTests/`. Parallel units use separate worktrees.

Accepted when `swift test --package-path <package>` exits 0 for every package touched, without warnings from our files, the listed tests exist, and no temporary files are left. All fixtures are generated; tests launch nothing except where named. Waits are on conditions with a time limit.

| Unit | Model | Depends on | Wave |
|---|---|---|---|
| U1 manifest public | sonnet/low | none | 1 |
| U2 types, record, helpers | sonnet/high | none | 1 |
| U3 file copier | opus/medium | U2 | 2 |
| U4 ZIP reader | opus/medium | U2 | 2 |
| U5 image and video checks | sonnet/high | U2 | 2 |
| U6 library actor | opus/high | U3 | 3 |
| U7 PPTX inspector | sonnet/xhigh | U4 | 3 |
| U8 assets and page checks | sonnet/high | U1, U2 | 3 |
| F1 shared code, F2 load-sensitive tests | sonnet/medium, sonnet/low | U7, U8 merged; none | 4 |
| U9 PPTX preflight | sonnet/high | U5, U7 | 4 |
| U10 wiring, end to end | sonnet/high | F1, F2, U9 | 5 |

**U1.** Owns `SafeModeManifest.swift` in `PresenterPlayers`; adds to `SafeModeTests.swift`. Type, nested types and members public and `Codable`, with public initialisers. Tests: a fixed version 1 JSON still decodes; encode and decode gives the same value; existing tests unchanged.

**U2.** Owns `lib/Package.swift` (adds `../PresenterPlayers`), `LibraryTypes.swift` (all public value types and errors), `LibraryRecord.swift`, `LibraryPaths.swift`, `LibraryLimits.swift`, `Blocking.swift` (`runBlocking`, `withDeadline`), `LibraryLog.swift`, and the internal contract:

```swift
struct ProcessingJob: Sendable { let kind: ItemKind; let content: URL; let work: URL; let pdfNotes: PDFNotesPlacement?; let progress: @Sendable (Double) -> Void }
struct ProcessingOutcome: Sendable { var report: PreflightReport; var slideCount: Int?; var safe: SafePlacement; var safeSlideCount: Int; var thumbnailCount: Int }
enum SafePlacement: String, Codable, Sendable { case none, content, folder }
protocol EntryProcessing: Sendable { func process(_ job: ProcessingJob) async throws(CancellationError) -> ProcessingOutcome }
```

Tests: golden JSON of record version 1; unknown extra field accepted; newer and damaged told apart; a record whose path leaves its folder refused; badge table; `makeItem` ids differ; `refresh`; title cleaning; `runBlocking` resumes once under cancel, stall and late finish; `withDeadline` returns although the work never does.

**U3.** Owns `SourceInspector.swift`, `FileCopier.swift`. Tests: every kind by extension; checksum against a known value; image order 1, 2, 10; link, alias, FIFO, link inside a folder and a package; parent folder reached through a link works; source deleted, cut and grown during the copy (hook between pieces); stall (injected reader); cancel; no space (injected capacity); limits; destination modes; no leftovers after every failure.

**U4.** Owns `ZipReader.swift`; tests `ZipReaderTests.swift`, `TestZip.swift` (a small writer: stored entries, and deflate through `OutputFilter`, with fields that can be falsified). One test compares with an archive made by `/usr/bin/zip`. Tests: every refusal rule; wrong CRC; more data than declared; cut at each structure; ZIP64; 20,001 entries; a bomb stops at the limit with memory growth under 64 MB; 2,000 random mutations of a valid file never trap; the time bound only catches a hang (C13).

**U5.** Owns `ImageCheck.swift`, `VideoCheck.swift`, `BoxWalker.swift`; tests with a trimmed copy of M4's `TestMovie`. `func checkImage(_ url: URL) -> [PreflightIssue]`, `func checkVideo(_ url: URL) async -> [PreflightIssue]`. Open video with `AVAssetReferenceRestrictions.forbidAll`, as M4 does. Tests: every `image.*` and `video.*` row marked fixture; good files give no issue; JPEG with data after its end is not "truncated"; box sizes of 0, 1 and below 8.

**U6.** Owns `Library.swift`, `LibraryStore.swift`. Uses a fake `EntryProcessing`. `open(root:)` calls an internal `open(root:limits:processor:)`. Tests: each row of the event table, crash states built by hand on disk; two imports of one file at once give one entry; second `open` is `.inUse`, works after `close`; remove during processing; `setPDFNotes` clears `safeMode` before anything else is sent; old generations deleted at open; attempts; changes in order for two subscribers; library root reached through a link.

**U7.** Owns `PPTXInspector.swift` (outline and internal facts: fonts, embedded fonts, external relationships, macros), `XMLScan.swift`; tests `TestPPTX.swift` (builds decks with `TestZip`), `PPTXInspectorTests.swift`. Tests: order differs from file names; hidden slide; Strict namespaces; absolute and `../` targets; target leaving the archive; `AlternateContent` counted once; nested and zero-size groups; fonts from each place; entity bombs; UTF-16; deep nesting; missing parts.

**U8.** Owns `AssetWriter.swift`, `PageCheck.swift`. For PDF, images and video: runs the player, writes `safe/` and `thumbs/` in `job.work`, returns page issues. Tell "start page unreadable" from "file unreadable" by `slideCount` being set after `preload()` throws. Always `stop()` the player. Tests: PDF with each notes side (no pixel of the notes half in the JPEG, text in the manifest); the written folder plays in `PagedPlayer.safeMode`; the image kind writes no safe folder; video still; password; damaged; all `pdf.*` and `page.*` rows; page limit; disk limit; cancel; hung page (injected); the main-actor test.

**U9 and U10** are restated at the end of this file, with the fix units F1 and F2.

After U10: security review on Opus (high) in a fresh context, against "Rules for the ZIP reader and parser", the import pipeline and Risks 1 and 3.

## Not verified until real decks and engines exist

- Font false alarms, and whether PowerPoint for Mac shows fonts embedded on Windows.
- Whether the `pptx.links` and `pptx.macros` cases really open a dialog, and HEVC inside PowerPoint (S3).
- Video positions against a real export, including rotated and cropped videos and videos in placeholders (S6).
- Time and disk for real, heavy PDFs; copying from a real stick pulled out mid-copy; behaviour on macOS 14 and 15.

## Questions for the owner (work continues with the default)

1. **Where does the library live?** Default: `~/Library/Application Support/Presenter/Library`, hidden from daily view so nobody edits it by hand.
2. **Are old decks deleted?** Default: never automatically; only when the operator removes them. The speaker's original file is never touched.
3. **What happens when the same file is imported again?** Default: no second copy; the existing entry is offered and can be queued again.
4. **Does a red badge block queueing?** Default: no, a warning with one confirmation (built in M8).
5. **Is about 1.5 MB per PDF page acceptable for the 4K safe-mode copy?** Default: yes.
6. **Is it all right that Presenter reads the fonts inside the PowerPoint app?** Default: yes, read only; otherwise most decks show amber.

## Changes after U2 (orchestrator, 2026-12-22)

Confirmed as built; later units follow them.

- **C1.** `PreflightReport.result` appends slide numbers to an issue's text, at most 10 and then "and N more"; an issue's own `text` carries none. Issue texts that already name a slide ("On slide N: …") leave `slides` empty.
- **C2.** A record is also refused if its `id` differs from its folder's name or a count is negative or above 2^53. The path check compares bytes and also refuses `.`, empty parts and NUL.
- **C3.** Titles are for display only: they keep path separators; bidirectional isolates and line separators are removed; ends are trimmed.
- **C4.** Sizes are decimal. `LibraryID` is stored as a bare UUID string. `PPTXOutline` is declared in `LibraryTypes.swift`; U7 does not redeclare it.
- **C5, for U3 to U9.** `runBlocking` returns on cancel or stall while the work may still be running: work checks `probe.isCancelled` before creating each file and calls `progressed()` after each piece. `withDeadline` throws `BlockingError.timedOut`. Detection thresholds (such as the 2 s slow page) go into `LibraryLimits` by the unit that needs them.
- **C6, for U6.** The rule about three abandoned threads is not enforced yet (`AbandonedWork.shared.count` gives the number); `read(in:)` follows no links; a crash during `write` can leave an `item.json.<uuid>` file behind, which `open` must clean; `library.json` and `defaultRoot` are U6's.

## Changes after U3 to U8 (planner, 2026-12-22)

"Accepted" = stays as built. Evidence is the coders' reports unless marked otherwise; I read the code where a decision rests on it.

- **C7, copier (U3). Accepted.** A single image is a folder with one file, so it can be its own safe-mode copy. Copied files are synced in the copier; the commit syncs only the record and the folders. The end check looks at the whole source again. Known gap, accepted: an overwrite in place that keeps size and time is not noticed. The entry still matches its own checksum, and the checks run on the copy.
- **C8, media checks (U5). Accepted**, with the `video.hevc` row corrected: `hev1` is `video.unplayable`. One reason wins among reference, protected and unplayable; `video.truncated` may stand beside it. No rows for unusual colour or depth, long duration, or a late first frame without sound, because the player loses nothing there. Images over 100 megapixels are judged by drawing them (U8). A cut MPEG-TS stays undetected.
- **C9, ZIP reader (U4). Accepted; no new rule.**
  - Overlapping entries need no check of their own: the known attack counts one block many times, and each count adds to the declared total, which is limited to 20 GB, or 1 GB or 200 times the file. Our reader stops at the declared size. What remains is an archive that **lies** about its sizes and is then opened by PowerPoint. An overlap check would not stop that, and only unpacking everything would; listed for the security review and M6.
  - Data descriptors and bytes after a deflate stream are not used by the reader, and size and CRC are compared, so they cannot change what it returns.
  - Non-UTF-8 names and trailing bytes stay refused. Part names in real decks should be plain ASCII (reasoned); trailing bytes from old tools are possible (not verified). The red text therefore says how to repair the file. Look at both with the first ten real decks.
- **C10, library (U6). Accepted, one change.**
  - **Change (U10): a duplicate must have the same kind too**, the default in issue 42. `.ppt` and `.pptx` are one kind.
  - Short record writes on the library's own queue: accepted. It is neither the main thread nor the shared pool.
  - `LibraryRecord.read(in:)` follows links and only tests use it: removed in F1, so nobody picks it up later.
  - `resumeUnfinished` takes waiting entries only: accepted. What the operator cancelled waits for `recheck`.
  - Unread changes have no limit: accepted. Dropping one could lose a `removed`, an entry sends at most 4 a second, and a stream that is let go ends itself.
- **C11, PPTX inspector (U7). Accepted, two changes in U9.**
  - **All XML: 128 MB instead of 512 MB.** That is five times the measured 2,000-slide deck. By proportion the worst case falls from 37 s to about 10 s (reasoned; U9 measures it), which leaves room in the 30 s target.
  - **Too large is not the same as suspicious.** `totalTooLarge`, `partTooLarge` and `tooManyElements` give amber `pptx.partly-checked`, so an honest giant deck is not called broken. The limit on the declared total still catches bombs, as red.
  - A target that leaves the archive refuses the whole deck: accepted. A dead target inside it does not.
  - `MS Shell Dlg`, `MS Shell Dlg 2` and `System Font Regular` are placeholders, not fonts to install (reasoned): never reported.
- **C12, assets (U8). Accepted, duplicates removed in F1.** `EntryProcessor` calls `AssetWriter`; no conformance needed. The order and filter of an image folder become **one public function of the players**: if two copies drift apart, issues name the wrong slides. Unreadable slides are written black, so numbers hold. The serialized suite stays. Of the three untested branches, F1 covers the video that is too slow and hanging notes; the hanging image check stays untested, as it uses the same `offMain` path as the others.
- **C13, tests under load (issue 51), in F1 and F2.** A time bound in a test only catches a hang; what must hold is asserted by structure.
  - Stalled source: stall time 2 s instead of 0.3 s, and the test first waits until the read is inside the gate.
  - ZIP mutations: 60 s instead of 10 s, time printed.
  - Main actor: 250 ms instead of 50 ms, longest wait printed. The existing check that none of the 201 writes runs on the main thread is the real guard and stays. The 50 ms in "Concurrency" remains the goal for a quiet Mac, read from the printed figure.
  - Players' fragmented test movie: software encoder, as in the library's `TestMovie`.
- **C14, gaps found while restating U9.**
  - Embedded videos had no common limit: now 50 files and 300 s per deck, then `pptx.partly-checked`.
  - A video that is neither embedded nor linked (`brokenVideoSlides`) is `pptx.media-linked`, red; its text already fits.
  - Only parts listed as **videos** in the outline go through `checkVideo`; a sound would come back as "unplayable". Sounds are checked by extension only.
  - Slide numbers and `slideCount` count hidden slides too.

### Units still to build

Same acceptance rules as above. F1, F2 and U9 share no file and can run together; U10 starts when all three are merged.

**F1, shared code instead of copies.** sonnet/medium. Depends on: U7 and U8 merged.
- Owns, in `PresenterPlayers`: `ImagePageSource.swift` and its tests. In `PresenterLibrary`: `AssetWriter.swift`, `LibraryStore.swift`, `Library.swift`, `LibraryRecord.swift` and the tests `AssetWriterTests.swift`, `LibraryRecordTests.swift`, `ImagePageSourceTests.swift`; other library tests only where a removed name is used.
- Players: `PagedPlayer.imageFiles(in: URL) throws(PlayerError) -> [URL]`, public and `nonisolated`, is the code `ImagePageSource` runs itself. `AssetWriter.imageFiles` goes.
- Library: `AssetWriter` uses `FileCopier.freeSpace`. `checkNotStarted`, `assetsNotStored` and `contentReplaced` go; use `.checkTimeout`, `PageCheck.assetsMissing` and `.fileDamaged`. `LibraryRecord.read(in:)` goes; tests decode the data.
- Tests: public order and filter (1, 2, 10, hidden, text file, link); video player answering `.tooSlow`; notes that hang; the 250 ms bound (C13). No other behaviour changes: all existing tests pass with only renames.

**F2, load-sensitive tests.** sonnet/low. No dependency.
- Owns `FileCopierTests.swift`, `ZipReaderTests.swift` (library) and `TestMovie.swift` (players). Changes as in C13; no source file.
- Check: each changed suite 20 times with 12 busy processes beside it, all passing; result in the report. F1 and F2 together close issue 51.

**U9, PPTX preflight.** sonnet/high. Depends on: U5 and U7 merged.
- Owns `FontCatalogue.swift`, `PPTXCheck.swift`, `FontCatalogueTests.swift`, `PPTXCheckTests.swift`; in `LibraryLimits.swift`: `xmlTotalBytes` 128 MB, `pptxVideos` 50, `pptxVideoSeconds` 300.
- `struct PPTXCheck { var limits; var fonts; var abandoned; var freeSpace; func check(_ job: ProcessingJob) async throws(CancellationError) -> (report: PreflightReport, slideCount: Int?) }`.
- Order:
  1. First bytes. OLE header: `.ppt`, `.pps` give `pptx.old-format` (`isComplete` false), other names `pptx.locked-or-old`; stop.
  2. In one `runBlocking`: `ZipReader`, then `PPTXInspector.facts`. `tick` checks cancel, reports progress and ends at `pptxSeconds`; time up is `check.timeout`.
  3. Errors: `notPresentation`, `missingPart`, `damaged`, `wrongChecksum`, `lessThanDeclared`, `unreadable` give `file.damaged` with the PPTX text; the three size errors of C11 give `pptx.partly-checked`; everything else gives `pptx.suspicious`.
  4. Issues from the facts: fonts, links, macros, hidden, empty, over 8 videos, `listedSlides` above the outline.
  5. Videos, each part once: `.wmv`, `.asf`, `.wma` or an ASF header give `pptx.video-format` and nothing more. Others are extracted to `job.work` under our name with an extension from `mp4 m4v mov avi mpg mpeg 3gp 3g2`, passed to `checkVideo`, and deleted at once. Another extension gives `pptx.video-unchecked` with its slides; no free space or a limit reached gives `pptx.partly-checked`. The first video check that takes too long or stalls ends the loop, and the videos after it are `pptx.partly-checked` with a text of their own and their slides: each would leave one more thread behind, and three stop all checking (C6). Check cancellation after each `checkVideo`, since a cancelled one returns no issue. Results become `pptx.video`: "On slide N: ...", `slides` empty (C1).
- Fonts: `FontCatalogue(folders:)` answers `has(name)` by family or display name, ignoring case, from CoreText and from the folders; read once, off the main thread. Default folder: `DFonts` in `/Applications/Microsoft PowerPoint.app`; absent is fine. Skip the placeholders of C11. Clean names with `LibraryTitle.cleaned`, sort them, list at most 10, then "and N more".
- Tests: every `pptx.*` row and a clean deck that is green without issues; every error of `ZipError`, `XMLScanError` and `PPTXError` mapped (switch without `default`); font matches as above, embedded, no PowerPoint; a font name with control characters; sound not called unplayable; one video on two slides checked once; embedded WMV and reference movie; no extracted file left after success, failure and cancel; total deadline and both video limits lowered. Report the time and memory of a generated deck near 128 MB of XML in a release build.

**U10, wiring and end to end.** sonnet/high. Depends on: F1, F2, U9.
- Owns `EntryProcessor.swift`, `EntryProcessorTests.swift`, `LibraryRunTests.swift`; in `Library.swift`: `open(root:)` uses `EntryProcessor`, `NoProcessing` goes, `commit` compares the kind; the matching rows in `LibraryTests.swift`; the M7 lines of `docs/WORK_PLAN.md`.
- `EntryProcessor: EntryProcessing`: PDF, images, video to `AssetWriter`; PowerPoint to `PPTXCheck`, with `safe: .none`, no thumbnails and **no** `assets.missing`, since that copy comes with M6; Keynote: a file must start as a ZIP and a package must not be empty, else `file.damaged`, then `keynote.unchecked` with `isComplete` false; HTML cannot get here and returns an unchecked empty outcome.
- Tests:
  - Each kind imported, its item played through a real `OwnPlayerFactory`: primary for PDF, images and video, safe mode for the same three, "format not supported" for PowerPoint and Keynote.
  - A damaged PDF, a cut picture in a folder, a single image; badge and texts as in the catalogue.
  - The same bytes as `x.pptx` and `x.pdf` give two entries; the same kind under another name gives a duplicate.
  - `setPDFNotes` on a wide PDF: new copy without notes in the picture, `pdf.wide` gone, `refresh` gives the new folder.
  - The import cut at each `LibrarySystem.step`, reopened: a whole entry or none, then `resumeUnfinished()` finishes it with the real processor.
  - Five imports at once; cancel during a real check.
  - A generated 50 MB PPTX with stored media: checks print their time and stay under 30 s. The goal in a quiet release build is 5 s; report that figure.
- Also: tick the finished parts of M7 with a note on what waits, and open the issues for font install, transcode, the helper process, video inside PDF, and archives that lie about their sizes (M6).

Then the security review as described under "Units of work", with C9 and the new limits in its brief.

## Changes after the reviews (orchestrator, 2026-12-22)

Built in the fix round; these replace what the sections above say where they differ ("Concurrency", C6 and the U6 paragraph still describe the old abandoned-thread rule).

- **C15, abandoned work (findings L2, S4, S5).** The limit of three counts work that is still held: the count goes down when given-up work returns, and cancelled work counts until it returns. Nothing is refused: while three are held the queue pauses, entries stay `waiting`, and it goes on by itself when one returns; otherwise `resumeUnfinished` takes them at the next run. A PowerPoint deck's video checks stop at the first one that times out or stalls; the videos after it get "A video in this deck could not be checked in time, so the videos after it were not checked." (`pptx.partly-checked`). The operator sees "waiting" without a reason; showing the reason is M8's.
- **C16, a recheck keeps the safe-mode copy (L1).** If a recheck makes no safe-mode copy (no room, a time-out, a failed move, a check that could not begin), the entry keeps the assets it has and `open` does not delete them. New note `assets.kept` in place of `assets.missing`; the badge colour comes from the new check. `setPDFNotes` still gives up the old copy. An image entry whose own content is found damaged no longer counts as its own safe-mode copy.
- **C17, limits (S1, S3, S6).** Speaker notes: 20,000 bytes per slide and 4,000,000 per deck, cut at a character boundary, with `pdf.notes-shortened` (amber: "Some speaker notes are too long and are cut short in the safe-mode copy."). The PDF source reopens the document when loaded pages hold more than 10,000,000 units of comment text and caps one page's joined comments at 1,000,000 scalars; this applies to the show's player too, only for such files. Whole-deck deadline for asset writing: 600 s, then `deck.partly-checked` (amber: "Preparing the deck took too long, so it was only partly prepared. Test it before the show.") and `isComplete` false. The library draws PDF pages at utility priority; the show's player keeps its own. Known: one page that lists the same large comment 100 times still costs about 500 MB inside PDFKit.
- **C18, checks (K1 to K5, K7).** `video.sound-unplayable` (amber) when no enabled sound track can be decoded. Fonts are matched by every family and full name in a font file's name table, in all languages. `pptx.video-unchecked` (amber, with slide numbers) for video formats that cannot be checked; `3gp` and `3g2` are checked. A picture or sound that a shape uses and whose part is missing is amber (`pptx.media-linked`, second text); a missing video stays red. Issues that belong only to hidden slides are capped at amber and say so. Not detected: cut MPEG program streams (`.mpg`, `.mpeg`), DTS or MP2 sound in `.mp4`.
- **C19, the lock.** `Library.deinit` releases the lock before it ends the change streams, and releasing unlocks explicitly before closing, so a copy of the descriptor held for a moment by a starting program does not keep the lock.
- **Not fixed, recorded elsewhere.** S2 (a crafted movie that uses gigabytes inside AVFoundation): issue 61. K6 (media both embedded and linked reported as not in the file): to be checked with a real deck, issue 13. Two code comments are out of date (`PPTXCheck.swift` about "until a restart", `LibraryLimits.swift` about "in one run"): to be corrected with the next change to those files.
