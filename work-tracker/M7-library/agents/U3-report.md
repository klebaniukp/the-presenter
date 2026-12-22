# M7 U3: source inspection and file copier (2026-12-22)

Branch `feat/m7-3-copier`. Nothing committed.

## Changed (all new, under `Packages/PresenterLibrary`)
- `Sources/PresenterLibrary/SourceInspector.swift`: `SourceInspector.inspect(url)` gives an `ImportSource` (kind, files in stored order, folders, size, times) or an `ImportError`; `runImportStep` (`runBlocking` with import errors).
- `Sources/PresenterLibrary/FileCopier.swift`: `FileCopier.copy(source, id:, into:, progress:)` gives `CopiedContent` (name, checksum, byte count). `FileCopier.System` holds what tests inject: read, write, free space, a hook between pieces.
- Tests: `ImportFixtures.swift`, `SourceInspectorTests.swift`, `FileCopierTests.swift`.

## Checks
- `swift build --package-path Packages/PresenterLibrary`: `Build complete!`. `--build-tests` from an empty scratch path: 0 `warning:` lines.
- `swift test --package-path Packages/PresenterLibrary`, three times, each exit 0 (31 tests before, 64 now):
  - `Test run with 64 tests in 0 suites passed after 2.087 seconds.`
  - `Test run with 64 tests in 0 suites passed after 2.000 seconds.`
  - `Test run with 64 tests in 0 suites passed after 1.889 seconds.`
- `grep -rn 'try!\|fatalError\|as!' Packages/PresenterLibrary/Sources`: empty.
- Temporary files: two `presenter-library-*` folders were in `$TMPDIR` at the end. Neither is from U3: one was there before U3 had any code, the other holds generated `.mov` and `.bin` files, which U3's tests do not make, and another checkout's test run was going. Left alone.

### Mutations (each restored byte-identical, `cmp`)
| Mutation | Failing test |
|---|---|
| (i) a link inside a package is taken as a file | `aLinkInsideAPackageRefusesItAll` |
| (i b) `O_NOFOLLOW_ANY` removed from both `open` calls | `aFolderThatChangesDuringTheCopy` (gives `.changedWhileCopying` instead of `.isLink`: the second look still refuses) |
| (ii) checksum from reading the source again | `theChecksumIsOfTheCopiedBytes` |
| (iii) copy kept after a cancel | `cancelBetweenPieces` |
| (iv) no cancel check before creating a file | `cancelBeforeAFileIsCreated` |

## Differences from the spec and the brief
1. **Mutation (ii) cannot be caught by a plain "grown" test**: a grown source is refused, so there is no checksum to compare. The test that catches it lets the source grow, be cut back and be overwritten, with its old time restored, as FAT's coarse times could hide.
2. **A single image is stored as a folder** with `0001.<ext>`. `safeMode.directory` is the content folder, and `SafeModePageSource.open` refuses a path that is not a folder. Its checksum is therefore the folder kind.
3. **`fsync` of the copied files and folders is done here**, not at the commit: the files are open here, and syncing up to 5,000 of them would block the actor.
4. **"Compare at the end" is a second full look** at the source after the last file, so an added or removed file in a folder is found too.
5. Choices where the spec is silent:
   - Folder checksum lines use the bare hex hash, without `sha256:`. Package files are ordered by the bytes of their path. Empty folders are copied but not in the checksum.
   - A folder with the extension of a supported file type or of a known package (`.app`, `.rtfd`) is refused as `.unsupportedType` with advice "It is a folder, not a file."
   - Hidden files in an image folder are skipped and do not count towards 5,000 (sticks are full of `._` files); other visible files do count. In a package everything counts, folders too.
   - An alias is skipped in an image folder and refuses a package, like a link. A FIFO in a package refuses it.
   - Only extensions of ASCII letters and digits are accepted.
   - Free space is the larger of the "important usage" and the plain figure, because the first can be 0 on some disks (reasoned, not verified).

## Not verified
- A real USB stick pulled out or falling asleep during a copy; FAT and exFAT disks; network disks; iCloud files that are not downloaded (they would have to arrive within the stall time).
- Two names in a package that collide on the library's disk: mapped to `.sourceUnreadable` by the code, but no test, since it needs a case-sensitive source disk.
- A disk that is really full (`ENOSPC` is injected).
- That an abandoned thread closes its files: it stops reading and adds nothing (tested); closing is by `defer`, not measured.
- An overwrite in place during the copy that keeps size and time is not noticed. The checksum is still that of the copy.
- macOS 14 and 15; a release build.

## Notes for U6
- Call order: `SourceInspector(libraryRoot:limits:).inspect(url)`, then `FileCopier(limits:).copy(source, id:, into: staging/<uuid>, progress:)`. `into` must exist (make it 0700); the library root must exist, else `.libraryNotWritable`.
- `CopiedContent.name` is the record's `content`; `checksum` and `byteCount` go into the record as they are.
- When `copy` throws, the copy is already gone from the work folder, also after a cancel or stall with the thread still hanging, and that thread can create nothing later. The staging folder itself is U6's to delete.
- If a cancel comes as the copy ends, `copy` may still succeed: check for cancellation before the commit.
- The content is already synced; the commit needs `fsync` only for `item.json` and the staging folder.
- `progress` is called on a background thread after every 1 MB piece, not throttled, and not at all for an empty file. The time spent waiting for free space or `fsync` counts towards the 30 s stall.
- One copy at a time is not enforced here. `limits.abandonedThreads` is not either.
- Title of an image folder: `LibraryTitle.of(url, isImageFolder:)` needs true only if the source was a folder, not for a single image. `source.kind == .images && source.files.first?.path.isEmpty == false` tells.
