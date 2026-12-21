# U9 report: persistence and restore

Status: done, not committed. Branch `feat/m1-9-persistence`.

## Changed
Three new files under `Packages/PresenterCore/`; no existing source or test touched.
- `Sources/PresenterCore/ShowSnapshot.swift`: the spec's block, extracted by script, identical.
- `Sources/PresenterCore/ShowStateStore.swift`: the spec's block, extracted by script, identical.
- `Tests/PresenterCoreTests/PersistenceTests.swift`: the tests; the two golden files are string literals in it, as the
  spec says (made-up titles, relative paths).

No spec code needed a fix. U9 lists no "Adds"; the `Codable` conformances were already there.

## Tests (cases)
`restore` 13, `afterRestore` 13, `golden` 2, `errors` 25, `store` 11, `storedNames` 7, `emptyContentIsStoredByName` 1,
`restoreCasesCoverEveryColumn` 1, `returnToADeckThatWasRemovedBeforeTheCrash` 1, `sizeGrowsWithTheQueue` 1.
Before: 62 tests, 1062 cases. After: 72 tests, 1137 cases.

## Checks
- `swift test --package-path Packages/PresenterCore`, three times: each exit 0,
  "Test run with 72 tests in 0 suites passed" (0.89 to 1.00 s), no `warning:` or `error:` lines; no
  `PresenterCoreTests-*` directory left in the temporary folder after any run.
- The same with a fresh `--scratch-path`: exit 0, 0 `warning:` lines.
- `scripts/test.sh`: exit 0, "All 1 packages passed" (import guard included).
- `swift test --enable-code-coverage --no-parallel`: exit 0. `llvm-cov report`: exit 0, TOTAL regions 321, 0 missed;
  lines 431, 0 missed; `ShowSnapshot.swift` 10 regions, 24 lines; `ShowStateStore.swift` 14 regions, 15 lines; every
  source file 100% of both.
- Mutations (sources restored byte-identical with `cmp`, then 72 tests passed):
  - (i) `queueAnchor` renamed in all sources and in the test code, golden literals left alone (as an IDE rename
    would): exit 1, `golden` "a deck showing" failed 3 expectations; nothing else failed.
  - (ii) restore keeps `preload`: `golden` and `restore` (several columns) failed.
  - (iii, extra) `.atomic` removed: `store` `.replacesWholeFile` and `.unwritableFolder` failed.
- Probe (temporary test, removed): 100 queue items with safe mode encode to 25,629 bytes in 0.9 ms, debug build.

## Disagreements and gaps (nothing changed for them; the owner or orchestrator decides)
1. **Error kinds.** The brief asks for a distinct error for corrupt data, empty data, a newer version, a missing
   field and an unknown enum case. The spec's `ShowSnapshotError` has only `corrupt` and `newerVersion(n)`. Built as
   the spec says: everything except a newer version is `corrupt`. Finer kinds would be a design change.
2. **A crafted file can trap (run).** A valid version 1 file with `lastToken` = `UInt64.max` restores, and the next
   start crashes in `nextToken()` (signal 5, arithmetic overflow). The app cannot write such a file in practice; a
   hand-edited or damaged one could. Possible fix: `restore` treats an implausibly large token as corrupt.
3. **A failed move-aside is not protected.** The doc comment on `load` says the next save cannot destroy the file.
   That holds only when the move succeeds. If `<name>.unreadable-<seconds>` already exists, `movedTo` is nil (tested)
   and the next save writes over the unreadable file (reasoned from the code).
4. **A missing optional field is not an error (run).** A file without `queueAnchor` restores with nil. So renaming an
   optional stored field reads old files and silently drops the value; the golden test is what catches it.

## Not verified
- Behaviour on macOS 14 and 15. In particular the golden tests compare bytes, and key order and number formatting of
  `JSONEncoder` there were not checked.
- `.atomic` across a power cut, or on a non-APFS volume. The hard-link test shows only that the old file is not
  written over.
- A golden file holds one case per enum; the other case names are pinned by `storedNames`, but their associated
  layout is that of the same types. `transitioning` and `showing` are in the golden files, `empty` has its own test.
- Restore is not part of the random walk.

## Notes for M9 (crash recovery)
- After `load`, send `returnTo(interrupted.item.id, slide: interrupted.slide)` or `goLoop`. `returnTo` also works for
  a deck that had been removed from the queue (tested).
- `interrupted` is nil when the loop or situational was on, and the result does not say which; also nil if the loop
  was still starting after a deck (`lastPresented` then holds that deck).
- Not restored: cover (black, frozen), end guard, `hasEnded`, safe mode. A deck that had ended or was in safe mode
  comes back as a normal start in primary mode at the saved slide.
- `savedAt` is written but not returned by `decode`; a "resume?" prompt that shows the age needs it added.
- `unreadable(_, movedTo: nil)` means the bad file is still in place (see 3). A file that exists but cannot be read
  (permissions) is reported as `corrupt` too.

## Notes for M4 (effect handler)
- `persist`: the handler saves the state passed with the effect, off the main thread, and keeps only the newest; the
  core does none of that. Saves must not run concurrently out of order.
- `save` does not create the folder; it throws if it is missing.
- Call `load(now:)` once at start-up, before any save. Set-aside files are never cleaned up.
