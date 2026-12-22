# F1, shared code instead of copies: report (2026-12-22)

Status: done, not committed. Branch `feat/m7-f1-shared`.

## What changed
Players:
- `ImagePageSource.swift`: the folder listing moved, body unchanged, to `public nonisolated static func PagedPlayer.imageFiles(in:) throws(PlayerError) -> [URL]`; `ImagePageSource.open` calls it.
- `ImagePageSourceTests.swift`: new test of order and filter (1, 2, 10, hidden, text file, link).

Library:
- `AssetWriter.swift`: own `imageFiles` and `freeSpace` removed; uses `PagedPlayer.imageFiles` and `FileCopier.freeSpace`. A listing that fails still gives an empty list, as before.
- `LibraryStore.swift`, `Library.swift`: `checkNotStarted`, `assetsNotStored`, `contentReplaced` replaced by `.checkTimeout`, `PageCheck.assetsMissing`, `.fileDamaged`.
- `LibraryRecord.swift`: `read(in:)` removed.
- `LibraryRecordTests.swift`, `LibraryFixtures.swift`: decode the data instead.
- `AssetWriterTests.swift`: hanging notes (a second case of the hung-page test), a video player answering `.tooSlow` (a second case of the refusing-player test), main-actor bound 250 ms, `FileCopier.freeSpace`.

## Checks and results
- `swift build --build-tests`, both packages, fresh scratch folder: complete, no warnings or errors.
- `swift test`, three runs in a row each: players 115 of 115 (exit 0 x3); library 211 of 211 (exit 0 x3). Before: 114 and 212.
- `scripts/test.sh`: exit 0, all 6 packages passed.
- Mutation (sort order reversed in `PagedPlayer.imageFiles`): the players' new test and three others failed, and in the library `imageProblemsNameTheirSlides` and `imagesGetThumbnailsAndNoCopy` failed. Restored; compared byte for byte.
- Forbidden-pattern grep (`try!`, `fatalError`, `as!`, force unwrap) over both `Sources` trees: empty.

## Earlier failed runs (load average about 100 to 125, from other work on the machine)
- Players, one run of three: `aSlideStartsItsVideosOneByOneUpToALimit` (`SafeModeTests.swift:558`, `shown <= playing() + 1`, 64 issues). F1 does not touch that test or the video overlays. It passed in the later runs at lower load. This looks like a load-sensitive test outside F2's list; worth adding to issue 51.
- Library, one run of three: the new hanging-notes case failed with its 1 s page limit. I raised `pageSeconds` and `slowPageSeconds` to 5 s in that test (both cases), so only the hang reaches the limit (C13). The test now takes about 4 s longer per case. The three library runs above are from after this change.
- Other tests with 1 s limits (`aHungOpenEndsTheCheck` and others) were not changed.

## Differences from the spec
- One test removed: `aRecordInAFolderOfAnotherNameIsRefused` (and its helper `readError`). It tested only `read(in:)`. The same two cases (another folder's id, no `item.json`) are covered at `open` by the table in `LibraryRecoveryTests.swift`. Hence 211, not 214.
- The new public function is in `ImagePageSource.swift` (an F1 file), in its `extension PagedPlayer`, not in `PagedPlayer.swift`.

## Not verified
- Behaviour on macOS 14 and 15.
- The tests under the deliberate load of 12 busy processes (that is F2's check).
- The hanging image check stays untested, as the spec says (C12).
