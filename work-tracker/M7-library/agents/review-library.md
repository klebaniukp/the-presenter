# M7 review: library state and concurrency (2026-12-22)

Read at `main`, f2330c4. Paths are under `Packages/PresenterLibrary/Sources/PresenterLibrary/`.

**Verdict: Ready after fixes.** Blocking: none. Should fix: 2. Minor: none.

"Verified" means a probe test ran in a temporary copy of `Packages/`, which has been removed.

## Should fix

### 1. A recheck that cannot make a new safe-mode copy throws away the good one

**Where:** `Library.swift:519-523` and `546-554`; the same path from `435` and `481` (no room to begin) and `541` (assets not stored).

```swift
guard outcome.hasFolder else {
    var record = record
    finish(&record, with: outcome)
    return settle(record)
}
...
record.assets = LibraryRecord.Assets(
    generation: generation ?? record.assets?.generation ?? 0, safe: outcome.safe,
    safeSlideCount: outcome.safeSlideCount, thumbnailCount: outcome.thumbnailCount)
```

**Scenario:** A PDF is imported, checked and green, with a safe-mode copy. Later the disk drops below the 2 GB reserve, as it does when videos are imported. The operator presses recheck. The new check cannot write its pictures, so its outcome says `safe: .none`, and `finish` overwrites the record's assets with that. The entry loses its safe-mode copy and thumbnails, `refresh` removes the copy from the item in the show, and the next `open` deletes the files. If the deck then fails on stage, nothing takes over.

The old copy was still correct. The library's copy of the file never changes, and `setPDFNotes` empties the assets itself before it asks for a new check, so any assets still in the record match the current notes side.

**Proof (verified):**
- Real `AssetWriter`, three-page PDF, free space reported as 1.9 GB before the recheck. Before: safe copy with 3 slides, green. After: `safeMode` nil, amber "There is no safe-mode copy, so nothing takes over if this item fails."
- Fake processor with the same outcome: the old folder is on disk after the recheck and gone after the next `open`.
- Images, with `staging` not writable at the recheck: before, green with a safe copy; after, `safeMode` nil, badge "unchecked", **no issue at all**. The pictures are their own safe-mode copy and were still there.
- Reasoned, not run: a page or open timeout during a recheck takes the same path (`AssetWriter` returns `.none` when timed out).

**Against the accepted behaviour:** the event table says "Disk full in steps 6 to 7: entry stays, `done`, without assets". That fits a first check. It does not say that an existing good copy is lost, and an existing test takes the opposite view for the abandoned-thread case: `afterThreeAbandonedThreadsNoCheckStarts` asserts "A good safe-mode copy is not lost by it." The comment on `recheck` says "The present ones are kept until then", meaning until new ones are made.

**Smallest fix:** when the outcome has no safe-mode copy and the record has one, keep `record.assets`, take over the report and slide count, and leave out `assets.missing`. Apply it in the one place all these paths use (`finish`). Add a test: a recheck without room keeps `safeMode`.

### 2. Three stalled imports turn every later check red until the app restarts, though no thread is held any more

**Where:** `Library.swift:422-428`, `Blocking.swift:20-30`, `SourceInspector.swift:308`.

```swift
guard abandoned.count < limits.abandonedThreads else {
    // Each of them still holds a thread, and may hold much memory.
    record.report = PreflightReport(issues: [.checkTimeout], isComplete: false)
    record.processing = .done
```
```swift
/// Stalls and missed deadlines so far. It never goes down.
var count: Int { counts.withLock { $0.abandoned } }
```

**Scenario:** The operator chooses three files on a stick that stops answering for 30 s. Looking at the sources is not queued, so all three stall together and the count is 3. The stick is replaced and the blocked threads end. From then on every imported deck, also from a good stick, is not checked at all. It gets the red badge "Checking this file took too long. Test it before the show.", which is untrue, and no safe-mode copy. The result is stored as `done`, so `resumeUnfinished` does not repeat it after a restart; each entry needs a recheck by hand.

**Proof (verified):**
- Three imports with a read that stalls and then returns: all `sourceStalled`. All three threads had ended (counted in the probe), `abandoned.count` was still 3. A good file imported next: 0 checks started, red, `safeMode` nil. After close, open and `resumeUnfinished`: still `done`, red.
- Three `runImportStep` calls at once, stalling and then returning: count 3, late answers 3.

**Against the accepted behaviour:** the spec records "After 3 abandoned threads in one run, new checks end with red `check.timeout` without starting", to limit threads that are held. The code counts abandonments, not threads held, so the rule stays on when its reason is gone. An import stall from a bad stick is enough to trigger it.

**Smallest fix:** let the number the rule reads go down when abandoned work returns. `settle` already tells late work that it lost; it must only distinguish "lost to a stall or deadline" from "lost to a cancel", since the latter was never counted. Keep the total for the log if wanted. Add a test: three stalls that end, then a check that starts.

## Probed and found sound

- **Races between all calls:** 3 runs of 60 rounds, each round 180 random calls from 6 tasks (import, cancelled import, remove, `setPDFNotes`, recheck, cancel, rename), half the rounds closed in the middle. Every import was awaited in the rounds that were not closed early, and every entry reached `done` or `interrupted`. Also held: one entry per checksum, a new import still worked, no `changed` after `removed`, the event stream folded to exactly `entries`, disk equal to memory, `attempts` 0, `staging` empty, and the next `open` gave the same entries.
- **Notes side:** in the same rounds, no published safe-mode copy that could be read was of the other side.
- **Retracted:** a first version of this probe reported unfinished entries. It had not waited for its own running imports; with that corrected, all three runs passed.
- **Cost of `open`:** linear. 500 entries 0.07 to 0.19 s, 1,000 entries 0.13 to 0.16 s, 2,000 entries 0.25 to 0.27 s (debug build, small records). `entries` with 2,000: 2 ms.
- **Old generations at `open`:** 50 folders of 400 small files (20,000 files) took 1.2 s. `open` waits for this before the show is restored; not reported, since a normal day leaves far fewer.
- **Syncing a finished asset folder** with 4,000 files that were synced before: 0.1 s, so it does not use up the 2 s of `close`.
- **Existing tests:** 269 passed in the unchanged copy.

## Read and found sound (reasoned, not run separately)

- `Answer` in `Blocking.swift`: every path resumes once, also when settled before the waiter arrives; a delivered value is not kept by the watchdog.
- Turn-taking of copies when a cancel meets the hand-over: the turn is passed on in every order.
- Crash count: raised before the file is opened, restored on cancel, kept when a recheck crashes again.
- Recovery at each step of commit, publish and evict: a whole entry or none.
- Tests in `LibraryTests` and `LibraryRecoveryTests`: they assert what their names say.

## Not reported, because already accepted

- A check that does not end within the 2 s of `close` counts as an attempt (U6 report, point 5).
- Unread changes without limit, and record writes on the library's queue (C10).

## Not checked

- Hostile files and path confinement, and the checks and pictures themselves (other reviewers).
- `LibraryRunTests` and `EntryProcessorTests` for what they assert; they were only run.
- A real slow or pulled stick, a disk that is really full, a real power cut, macOS 14 and 15.
- A check that hangs and is cancelled by the operator before its deadline is not counted as abandoned (read in `Blocking.swift`; effect not probed).
