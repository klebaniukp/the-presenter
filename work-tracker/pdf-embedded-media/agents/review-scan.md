# Review: PDF scan for video, sound and scripts (commit d119f56, already on `main`)

Reviewer: Opus 5.6, fresh context, 2026-12-22. `f` = `Packages/PresenterLibrary/Sources/PresenterLibrary/PDFActiveContent.swift`.

**Verdict: Ready after fixes.** No blocking finding, nothing that calls for a revert. No crash, endless loop or memory
growth found; no text of the file leaves the scan. One Should fix (false amber), four Minor.

## Blocking

None.

## Should fix

### S1. One long web link makes a healthy PDF amber and "not fully checked" (`f:171`, `f:192-194`) — verified

```swift
guard let address = text(action, "URI"), isMediaFile(address) else { return }
...
guard CGPDFStringGetLength(string) <= Self.targetBytes else {
    found.isComplete = false
```

- Input: a link to `https://mermaid.live/edit#` + 5,000 characters.
- Result through `AssetWriter`: `pdf.partly-checked` ("This PDF is too complex to be checked fully for video and
  sound"), `isComplete` false. The same on every recheck.
- The length does not matter for a web link: `https:` can never be media here. So the warning is false, not cautious.
- How common (reasoned, not measured): normal addresses are far below 4,096 bytes, also with tracking or mail
  safe-link wrappers. Links that carry their content in the address (diagram and code playgrounds, signed URLs,
  `mailto:` with a body) can pass it. Rare per deck, but it happens to honest files.
- Fix: for `/URI`, read the scheme from the first bytes (`CGPDFStringGetBytePtr`, at most 64) before the length check
  and return if there is one other than `file`. Keep the limit for everything else.

## Minor

### M1. Relative and `file:` links with `#...` or `?...` are missed, silently (`f:199-202`) — verified

```swift
guard let name, let dot = name.lastIndex(of: ".") else { return false }
return Self.mediaExtensions.contains(name[name.index(after: dot)...].lowercased())
```

- `/URI (a.mp4#t=10)`, `(clips/a.mp4?autoplay=1)`, `(file:///x/a.mp4#t=5)`: no issue, `isComplete` true (green).
- Also silent: `/URI (C:\clips\a.mp4)`, because `c` is taken for a scheme (`f:172-173`), and `/URI (run:a.mp4)`.
- The code follows the spec's words ("extension after the last `.`"); the gap is in the spec. How often exporters
  write these is not verified.
- Fix, for `/URI` only: cut at the first `#` or `?` before taking the extension; treat a one-letter scheme as none.

### M2. Neither the time limit nor a cancel is looked at inside the action loop (`f:130`) — verified for cancel

```swift
while index < queue.count {
    guard index < Self.actionsPerEntry else {
```

- `goesOn()` runs per page and per annotation, but one annotation can resolve 16 actions, each with several indirect
  objects, and each of those can sit in its own compressed object stream.
- 15 MB file, one annotation, 15 chained actions in 15 streams of 1 GB unpacked: cancelled at 1.0 s, the thread ran on
  until 5.6 s. Time grows with the file, so the 10 s limit can be passed the same way (reasoned). `progressed()` is not
  called either, so the 20 s stall can throw away media pages already found.
- Bounded by 16, so not endless. Fix: `guard goesOn() else { return }` as the first line of the loop.

### M3. One packed object can hold a scan thread for minutes, and this one counts towards the pause — verified / reasoned

- 2.3 MB PDF whose page 3 has its link action in a doubly compressed object stream (1 TB unpacked):

| | Time to outcome | `AbandonedWork.count` after |
|---|---|---|
| with the scan | 42.7 s | 1 |
| scan switched off | 21.4 s | 0 |

- The single CoreGraphics call returned after 320 s. A larger file holds it longer. Memory stayed flat in the 1 GB
  versions of this file (39 MB); it was not measured for the 1 TB one.
- The outcome is right (`pdf.partly-checked`, `check.timeout`). But three such files held at once reach
  `abandonedThreads = 3`, and `Library.pauseIfThreadsAreHeld` then pauses all checks until one returns (reasoned from
  the code). Drawing the same page also hangs, but was not counted.
- No check inside the scan can prevent this. It is behaviour accepted in C15. Recommendation: accept, and add the
  numbers to the spec's risk list.

### M4. More than 16 harmless actions on one button give amber (`f:131-133`, `f:148`) — verified; frequency reasoned

- `/S /Hide /Next [20 x /S /Hide]`: `pdf.partly-checked`. A harmless `/GoTo` whose `/Next` leads to itself: the same.
- Ordinary links have one action. Interactive exports with show/hide buttons could chain more; not verified on a real one.
- Fix: raise the constant to 64, together with M2 so that the time limit covers it. The cycle still ends.

## Answers to the questions

| Question | Answer | Label |
|---|---|---|
| Use after release | All use is inside `withExtendedLifetime(document)`; only `[Int]` and `Bool` leave. 1,500 pages correct with `MallocScribble` and `MallocPreScribble` | verified |
| Cycles | `/Next`, `/AA` to itself, `/Annots` holding itself, `5 0 obj 5 0 R`, two objects pointing at each other, `/Parent`: all end in milliseconds. A cycle in `/Kids`: CoreGraphics does not open the file, `pdf.partly-checked` | verified |
| Deep nesting | 1,000 to 2,000,000 levels of arrays or `/Next`: CoreGraphics refuses the page, `pdf.partly-checked`, no crash | verified |
| Huge data | 20 MB name 0.1 s; 20 MB string shared by 50,000 links 0.9 s, 129 MB peak; array of 1,000,000 shared by 2,000 pages with 16 actions of 4,000-byte names stops at 10.07 s, 104 MB | verified |
| Loops | Pages at most 2,000; annotations at most 100,000 for the file; actions at most 16 per entry. Time checked in the first two, not the third (M2) | read, verified |
| Main actor, cancel | Runs on a `runBlocking` utility queue. On cancel the caller goes on at once with `CancellationError`, the result is dropped, the thread ends at the next annotation | verified |
| Text leaving the scan | None: fixed issue texts, page numbers, no log call. CoreGraphics prints one fixed line for a bad file | read; line seen |
| Opens, runs or fetches what is named | No: only names and strings are compared | read |
| Page numbers | 1-based and right for nested `/Kids` (media on page 4 of 5). `/Annots` on a `/Pages` node is not inherited. A dangling kid: same numbering as PDFKit's `pageRef`, plus `pdf.partly-checked` | verified |
| User password | `AssetWriter` returns `file.password` before the scan; the scan alone gives incomplete | verified by the existing test |
| Limit reached, never clean | Held for annotations, time, actions, strings, missing pages and stall | verified, stall through `AssetWriter` |
| Swift 6 confinement | The references are locals of synchronous code in one closure; the closure takes `URL`, `Int` and limits. Builds in Swift 6 mode without warnings | verified |

Hand-made PDFs, found as the table says: indirect `/Subtype`, `/S` and `/A`; `/RichMedia` through indirect `/Annots`; `/3D`;
`/Rendition` on a link and on page `/AA`; `GoToR` with `/UF (A.Mp4)`; `Launch` with a UTF-16 `/UF`; `/F` media with
`/Win` program; an annotation in an object stream (the spec had this as not tested).
Silent, as they should be: `HTTPS://x/a.MP4`, attachment; document-level JavaScript through the existing test. `/A` as an
array is silent too: it is not valid PDF. `www.x.com/a.mp4` without a scheme is reported as media, as the spec's rule says.

False alarms: 300 PDFs from macOS and installed applications (over 60 kB each): all complete, no issue. These are mostly
not slide decks.

## Tests

In a copy: the build had no warnings; the result of `PDFActiveContentTests` and `AssetWriterTests` is in the last line.

## Not checked

PDFs from real exporters (Beamer, media9, Acrobat, InDesign, Keynote, PowerPoint); macOS 14 and 15; address sanitizer or
guard malloc; the queue pause of M3 end to end; the full package test suite; the app itself.

Test result: `Test run with 45 tests in 2 suites passed after 42.223 seconds`.

## After panel round 1 (2026-12-22)

- **M3: revised to "record only", no code fix.** The measurements stand (320 s in one call; 42.7 s and 1 held thread with
  the scan, 21.4 s and 0 without). The pause of the checks was reasoned from `Library.pauseIfThreadsAreHeld`, never run.
  An optional line in the spec's risk list is all that is asked.
- **M4: withdrawn.** No real exporter was seen to chain more than 16 actions on one button; the only examples were
  hand-made, and the 300 system and application PDFs gave no amber. The cap does what it is meant to do.
