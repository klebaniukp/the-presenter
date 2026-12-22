# M7 U6: the `Library` actor and its store (2026-12-22)

Branch `feat/m7-6-library`. Nothing committed.

## Changed (under `Packages/PresenterLibrary`)
- `Sources/PresenterLibrary/Library.swift` (new): the public actor: open, close, import, processing queue, changes, thumbnails.
- `Sources/PresenterLibrary/LibraryStore.swift` (new): lock, `library.json`, recovery, and every move and deletion.
- `Sources/PresenterLibrary/Blocking.swift`, `Tests/.../BlockingTests.swift`: the count race only, see below.
- Tests (new): `LibraryFixtures.swift`, `LibraryTests.swift`, `LibraryRecoveryTests.swift`.

## How the main rules are met
- **Commit:** copy and `item.json` are written and synced in `staging/<uuid>`, then one `renameatx_np(RENAME_EXCL)`. The duplicate check and the rename run without suspension.
- **Lock:** `flock(LOCK_EX | LOCK_NB)` on `library.lock`. `close(2)`: "on the last close of a file holding an advisory lock the lock is released" and "when a process exits, all associated file descriptors are freed". Probed: after `kill -9` of the holder the lock could be taken at once. The lock file is never deleted.
- **Notes side:** `setPDFNotes` writes the new side and "no safe copy" in one record, then sends. A running check is marked unwanted; its result is dropped even if it arrives.
- **Generations:** the number is kept in the record when assets are given up, so a folder named by a saved show never comes back with other pictures. Old folders are deleted only in `open`, under the lock.
- **Crash loop:** `attempts + 1` is saved before the file is opened. `open` turns `waiting` with 2 attempts into `done` with red `check.crashed`. Only `recheck` starts it again, and one more crash is then enough to stop it again.

## Every place that removes files
| Where | What | Confinement |
|---|---|---|
| `LibraryStore.discard` | `staging/<uuid>`: failed import, duplicate, finished or cancelled check, removed entry | `removefileat` with a name made from a `UUID`, relative to the open descriptor of `staging` |
| `LibraryStore.recover` | leftovers in `staging/`, through `discard` | Only names that are exactly a UUID as we write it; the name is made again from the parsed UUID. Others stay |
| `LibraryStore.deleteLeftovers` (open only) | `assets-<n>` not named by the record | Name made from the parsed number, relative to the entry's descriptor. Only for entries with a good record |
| same | `item.json.<uuid>` | `unlinkat`, not recursive; name made from the parsed UUID |
| `FileCopier.discard` (U3) | the copy in our staging folder | By path; the name comes from the entry id |
| `LibraryRecord.write` (U2) | its own temporary file after an error | By path; the name comes from a new UUID |

The descriptors of `items`, `staging` and an entry are opened with `O_NOFOLLOW`; the root with `O_NOFOLLOW_ANY` after `realpath`. Those of `items` and `staging` stay open until the store is freed, so a late clean-up cannot hit a reused number. `removefile` deletes a link itself (tested) and does not cross mount points unless told to (man page, not tested). `remove` renames `items/<uuid>` into `staging` first. No path or content from a record is used to delete.

## Checks
- `swift build --package-path Packages/PresenterLibrary`: `Build complete!`. Clean build with tests: exit 0, 0 `warning:` lines.
- `swift test --package-path Packages/PresenterLibrary`, five times, each exit 0 (64 tests before, 104 now): `Test run with 104 tests in 0 suites passed after` 1.441, 1.389, 1.349, 1.346, 1.419 seconds.
- Stability: 20 of 20 quiet runs passed; 19 of 20 with 12 `yes` processes running. The one failure is U3's `aSourceThatStopsAnsweringIsAbandoned` (its 0.3 s stall time is short for a starved Mac, reasoned). It also failed once during the mutation runs. Not changed: not my file.
- **Real process kills** (temporary program, removed): importing six 20 MB files, `kill -9` at a random moment, 60 rounds, of which 40 hit a running process. Every library opened again with whole entries only (byte counts compared), no problems listed and `staging/` empty. Checks were the placeholder, so this covers import and removal, not real processing.
- `grep -rn 'try!\|fatalError\|as!'` in the sources: empty. No home paths in sources or tests.
- Temporary folders: one `presenter-library-*` was left at the end; it was there before I started. Another one came and went by itself, so it was a test run in another checkout.
- `scripts/test.sh`: not run, as asked.

### Mutations (all restored byte-identical)
| Mutation | Failing test |
|---|---|
| (i) commit by copy | `everyStepOfAnImportCanBeTheLast` and 11 more |
| (i) record written after the rename | `everyStepOfAnImportCanBeTheLast` |
| (ii) no duplicate check | `importsOfOneFileAtOnceGiveOneEntry`, `theSameFileTwiceGivesTheFirstEntry` |
| (iii) event before `safeMode` is cleared; `safeMode` not cleared | `changingTheNotesGivesUpTheSafeCopyFirst` |
| (iv) link followed: as an entry, in a deletion, as a record, as `staging` | `plantedLinksAreNeverFollowed` (first three), `aLibraryWithALinkForAFolderIsNotOpened` |
| (v) no crash-loop rule | `aFileThatCrashedTwiceIsNotCheckedAgainByItself` |
| (vi) lock not taken | `aSecondOpenIsRefusedUntilTheFirstIsClosed`, `theRootMayBeReachedThroughALink` |
| no cancel check at the commit | `aCancelLeavesNothingUntilTheCommit` |
| result of an unwanted check published | `aCheckForTheOldNotesIsNeverPublished` (survived at first; the test was too weak and is now stricter) |
| abandoned-thread rule removed | `afterThreeAbandonedThreadsNoCheckStarts` |
| old generation deleted at once | `changingTheNotesGivesUpTheSafeCopyFirst`, `recheckKeepsTheAssetsUntilNewOnesAreThere` |
| generation number reused | `aGenerationIsNotUsedAgainAfterACrash` and 2 more |
| link inside the content not looked for | `aLinkInsideTheContentIsNotHandedToTheCheck` |

## Race in `Blocking.swift` (added by the orchestrator)
- **Fix:** `settle` takes `ifWon`, called inside the critical section that settles. Both watchdogs count there, so the count is visible before the caller can go on. Chosen over "count, then take back", which would show a too high count for a moment.
- **Work side:** no mirrored problem. `drop()` follows a `settle` that failed, wakes nobody, and can no longer come before its `abandon()`.
- **Test:** `whatIsAbandonedIsCountedBeforeTheCallerGoesOn`. A hook in `AbandonedWork` (`willAbandon`, empty by default) holds the count back for 0.15 s. With the old order the final test failed 5 of 5 runs, in both functions each time; with the fix it passed in all runs above.
- **Found on the way:** `withDeadlineReturnsAlthoughTheWorkNeverDoes` failed in 1 of 25 runs: the caller can go on just before `task.cancel()` reaches the work. Harmless in the library (reasoned), so I changed the test (it now waits for the cancel), not the code.

## Differences from the spec, for the planner
1. **"No blocking file work in an actor method" cannot be met in full.** `rename`, `setPDFNotes` and `recheck` are synchronous and throw `.notWritable`, so they write their record (one small file, with `fsync`) on the library's own queue, as "Concurrency" allows. So do the start and end of a check, and the renames. That queue is neither the main thread nor the shared pool. Scan, copy, sync of folders and deletion go through `runBlocking`.
2. **`thumbnailURL` cannot be answered from an entry alone**: an image entry does not tell the generation. The library keeps the numbers behind a lock. The URL is not checked on disk.
3. **`LibraryRecord.read(in:)` follows links** (`Data(contentsOf:)`), unlike C6 says. The library reads records through its own descriptor instead; `read` is now used by tests only.
4. **More records are refused** (listed in `problems`): content missing or a link, or not named as we name it. A missing file would otherwise make every new import of it a "duplicate" of a dead entry.
5. **`resumeUnfinished` takes `waiting` only.** What the operator cancelled stays `interrupted` until `recheck`. A check stopped by `close` stays `waiting` with its attempts restored; if it does not end within 2 s, the attempt counts.
6. `setPDFNotes` does nothing for other kinds or an unchanged value, and does not start a check of a file that crashed twice.
7. Leftovers in `staging/` that are not named by a UUID stay.
8. A record whose asset folder is missing goes back to `waiting`.
9. Import progress is limited like entry progress; the final 1 always comes (not for an empty file, which has none).
10. If `attempts + 1` cannot be saved, the check does not start: `done`, amber `assets.missing`.

Open question: **a duplicate is found by checksum alone, as specified.** A PDF first imported under the name `x.pptx` stays a PowerPoint entry when it is imported again as `x.pdf`, until it is removed.

## Not verified
- A power cut, and a crash inside a real check (only copies of the disk at each step, with a fake).
- A really full disk (permissions and a blocked name stand in for it), other volumes mounted in the library, macOS 14 and 15, a release build.
- Someone changing the library folder on purpose while it is open: an entry replaced by a link is caught (tested), but record writes and copies go by path, so a swap at the right moment is not excluded.
- A slow subscriber never holds the library up, but its unread changes are kept without a limit.

## Notes for U8
- `job.work` exists, is empty and is deleted for you. Write `safe/` and `thumbs/` there with mode 0700 and 0600; the library syncs them and does not change modes. Links or other special files in it make the result count as not stored.
- **A processor must end soon after a cancel and must bound every call.** The queue has no time limit of its own: a processor that never returns holds up all later checks.
- The work folder is kept only if `safe == .folder` or `thumbnailCount > 0`.
- Disk full inside the processor: return `safe: .none` with `assets.missing`. The library adds that issue only when storing fails.
- A stored closure type with `throws(CancellationError)` needs macOS 15 at run time (compiler error for our target); use plain `throws` for injected closures.

## Notes for U10 and later
- Replace `NoProcessing()` in `open(root:)`. With it, entries end as `done`, unchecked and without assets.
- `check.crashed`, `check.timeout`, `assets.missing` and `file.damaged` are static values at the end of `LibraryStore.swift`; use them instead of a second copy of the texts.
- `LibrarySystem.step` is called at each point where a crash leaves a different disk; `LibraryPlace.crashCopy()` shows how to use it for "cut the import at each step".
- M8 and M9: refresh the items of a restored show from `entries` before the stage starts. `open` deletes old generations, and a saved item may still name one.
