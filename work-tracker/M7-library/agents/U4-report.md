# M7 U4: ZIP reader (2026-12-22)

Branch `feat/m7-4-zip`. Nothing committed.

## Changed (all under `Packages/PresenterLibrary`)
- `Sources/PresenterLibrary/ZipReader.swift` (new): the reader and `ZipError`.
- `Tests/PresenterLibraryTests/TestZip.swift` (new): ZIP writer with fields that can be falsified; ZIP64.
- `Tests/PresenterLibraryTests/ZipReaderTests.swift` (new): 22 tests.

## API as built (internal)
```swift
final class ZipReader: Sendable {
    struct Entry { let name: String; let size: UInt64 }   // made only by the reader
    init(_ url: URL, limits: LibraryLimits = LibraryLimits(), tick: () throws -> Void = {}) throws
    let entries: [Entry]                                   // directory order; a folder ends with "/"
    func entry(named: String) -> Entry?                    // case and normalisation do not count
    func read(_ entry: Entry, limit: Int64, tick: ...) throws -> Data
    func extract(_ entry: Entry, to name: String, in folder: URL, limit: Int64, tick: ...) throws -> URL
}
```
- `init` checks the whole directory **and every entry's own header**, or throws. Contents are inflated on request, in pieces of 64 KB.
- `extract` takes the caller's file name (one path component), creates it with `O_EXCL | O_NOFOLLOW`, mode 0600, relative to the opened folder, and removes it after any failure. The folder itself may not be a link.
- Errors are `ZipError`, or whatever `tick` throws.

## Checks
- `swift build`, after a clean: exit 0, 0 warnings. With `--build-tests`: exit 0, 0 warnings.
- `swift test`, final code, three times in a row (31 tests before, 53 now): see "Final runs".
- Random mutations: default seed 20261222, and seeds 1, 2, 3, 987654321, 18446744073709551615: all pass, 0.5 to 0.7 s each for 2,000. Another seed: `PRESENTER_ZIP_SEED=<n>`.
- Memory at the bomb test: 17 MB resident growth (limit 64), the same in 60 runs.
- Opening 20,000 entries: 0.33 s in a debug build.
- Temporary probe, removed: the 58 `.potx`, `.pptx`, `.thmx` and `.ppsx` files inside the installed PowerPoint and Keynote apps all open, and all 12,716 entries (148 MB) read with the right size and CRC. Longest name 71 bytes.
- `grep` for `try!`, `fatalError`, `as!`, `&+`, `&-`, `&*` in the reader: empty.

### An intermittent failure, not in this unit
One of the first three full runs failed with 1 issue; its log was overwritten, so **which test it was is not known**. Later: 25 quiet runs, 48 runs eight at a time and 60 more runs passed; of 30 runs under heavy CPU load one failed, at `BlockingTests.swift:96`, `abandoned.count == 1` in `runBlockingGivesUpOnStalledWork` (U2). Cause, read in `Blocking.swift`: `watch` calls `answer.settle(.failure(.stalled))`, which wakes the caller, and only then `abandoned.abandon()`; the caller can read the count in between. `withDeadline` has the same order. It is likely, not proven, that the first failure was the same. Not changed here (not my file). It matters for U6, which counts abandoned threads.

### Mutations of the reader (each restored byte-identical, `cmp`)
| Mutation | Result |
|---|---|
| (i) `..` not refused | `unsafeNamesAreRefused` fails, 5 names |
| (ii) CRC not compared | `contentsMustBeAsDeclared`, `extractWritesOnlyTheChosenFile` fail |
| (iii) ratio limit removed | `declaredTotalIsLimited`, `bombStopsAtTheLimit` fail |
| (iii) total limit removed | `declaredTotalIsLimited` fails |
| (iii) limit per entry removed | `bombStopsAtTheLimit` fails: 268,435,456 bytes returned, and growth over 64 MB |
| (iii) goes on after the declared size | `bombStopsAtTheLimit`, `contentsMustBeAsDeclared` fail |
| (iv) `Data(capacity:)` of the declared size | `declaredSizeReservesNoMemory` fails (virtual size) |
| (v) symbolic links allowed | `entriesThatAreNotPlainAreRefused` fails |

The Mac is protected by the fixtures: the bombs really hold 256 MB at most, larger sizes are only declared, and the 16 GB of (iv) would be reserved but never touched.

These ran before one last edit of the reader, which only gave a condition in `checkedName` a name (`isFolder`); the full suite and all seeds were run again after it.

## Differences from the spec: stricter, or where it was silent
1. **Name length:** 1,024 bytes (`ZipReader.nameBytes`); the spec's table has none. For `LibraryLimits`, if wanted.
2. **Names** also refused: empty, with an empty part or `.` as a part (`LibraryPaths.isInside` is reused), or not UTF-8. An old archive with accented names in another encoding is therefore refused. A drive letter (`C:`) is not refused, as names never become paths.
3. **The directory must end exactly at the end record**, and the end record's comment exactly at the end of the file. A file with bytes after its end, or a signed directory, is refused as `damaged`.
4. **Own headers:** method, encryption, sizes and CRC must agree too, not only the name. Zeros are accepted if the header says that the sizes follow the content.
5. **Links** are refused whatever system the entry says it was made on. Devices and FIFOs marked in the attributes are not refused; nothing is ever created from attributes.
6. An entry that declares more than the caller's limit is refused before anything is inflated.

Not checked, as the spec has no rule: entries whose contents overlap (the limit on the declared total still holds), the data descriptor after an entry, bytes left over after the end of a deflate stream, and unused extra fields such as a second, Unicode name.

The reader logs nothing; the caller has the entry id and the error.

## Not verified
- Decks saved by real speakers, by PowerPoint for Windows, Google Slides or LibreOffice (only the files inside the two apps).
- macOS 14 and 15, a release build, a failing disk.

## Notes for U7 (and U9)
- Run it in `runBlocking` and pass `tick: { if probe.isCancelled { throw CancellationError() }; probe.progressed() }`.
- **All XML, 512 MB:** the reader keeps no sum. Pass `limit: min(limits.xmlPartBytes, what is left)` and subtract `data.count`. `entryTooLarge` is the answer when it is used up.
- Resolve a relationship target (percent-escapes, `..`, leading `/`) in memory first, then `entry(named:)`; its names have no leading `/`.
- Embedded videos: `extract(_:to:in:limit:)` with our own name and `limits.embeddedVideoBytes`. The free-space rule is the caller's: check `entry.size` first, and in `tick` if needed.
- OLE files (`D0CF11E0`) give `damaged`: look at the first bytes before opening.
- Suggested issue ids: `damaged`, `wrongChecksum`, `lessThanDeclared` to `file.damaged`; the other refusals to `pptx.suspicious`; `unreadable` and `notWritable` are faults of the disk, not of the deck.
- `TestZip.Entry("name", data)` and `TestZip([...]).data` build decks.

## Final runs
- `Test run with 53 tests in 1 suite passed after 1.887 seconds.`
- `Test run with 53 tests in 1 suite passed after 2.096 seconds.`
- `Test run with 53 tests in 1 suite passed after 2.173 seconds.`
