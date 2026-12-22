# Review: show session layer (pull requests 76 to 79)

2026-12-22, `f3cc449`, diff from `15972e6` of `Packages/PresenterCore` and `Packages/PresenterSession`. Fresh context, read-only. Probes ran in a copy outside the repository, since removed.

**Verdict: ready after fixes.** No blocking defect. Two should be fixed before the app creates a session (1 and 2). In every branch I read or probed the stage comes up, except when the show file itself cannot be read in time (see "Accepted by the spec").

File names are short for `Packages/PresenterSession/Sources/PresenterSession/…` unless given.

## Should fix

### 1. "Try again" in a second copy overwrites the newer show of the first

`ShowSession+Library.swift:90-93`, `SessionOutput.swift:8-10`

```swift
guard status.isRunning else { return }
noteMissing()
edit { _ in }
startSaving()
```
```swift
guard let saver, let state = unsaved else { return }
unsaved = nil
saver.save(state)
```

Sequence: copy A runs. Copy B is started by mistake, gets `inUse`, and reads the show as it is then. The operator works in A (adds two decks) and quits it. In B: "Try again". The library opens, and B at once writes the state it has held since its own launch (the loop start is enough to fill `unsaved`).

Result: A's work is gone from `show.json`, with no copy kept and no edit made in B.

Proof: verified (run), two sessions on one real library. After A quit the file had 2 queued decks; after `openLibrary()` in B it had 0, and the folder held only `Library` and `show.json`.

Smallest fix: when saving begins after the file was only read because of `inUse`, compare the file with what was read. If it has changed, move it aside under a name of its own first, as `startSaving` already does for a bad file.

### 2. `close` does not return while the library's queue is held

`ShowSession+Library.swift:163-165`

```swift
let isSaved = await finishSaving()
stage.saver = nil // from here on the file may be another copy's
await library?.close()
```

Only the save has a limit here. The library's own 2 s limit covers its imports and checks, but `close` must first get onto the library's serial queue, which also does short blocking file work (a rename, a record with its sync). If one of those hangs, `close` waits for it without end. The show file is on the same volume, so the hung write that the 2 s limit is for is likely to come with this.

Result: quitting hangs, against "closes within a bound".

Proof: verified (run). A removal was held on the library's queue through `LibrarySystem.step`; `close` had not returned after 6 s with the save limit passed, and returned when the hold ended.

Smallest fix: put `library.close()` under the same kind of limit as the save (one waiter, one timer), and go on when the time is up.

## Minor

### 3. Writes left behind by `close` still land, and more than one

`ShowSaver.swift:86-91` and `:30`, `ShowSession+Library.swift:164`

```swift
queue.async {
    self.writeNewest()
```
```swift
guard rename(temporary, target) == 0 else { throw Self.lastError() }
```

Sequence: a write hangs, a newer state waits, `close` gives up after 2 s and releases the lock, the next run saves its own show, the volume answers. Both old writes then run, the second one starting only after `close`.

Proof: verified (run). The next run had saved 0 queued decks; after the hold ended, 2 late writes landed and the file had the old 2 decks. Needs the old process to live on after `close`, so it is rare. `libraryFailed(.inUse)` drops a saver in the same way (reasoned, not run).

The U4 report says "Nothing can recall it". That is true only of a `rename` already under way. Smallest fix: a `stop()` on the saver that sets a flag under its lock; check it before each write and just before the `rename`.

### 4. A deck that left the queue while on stage starts again from an old copy

`ShowSession.swift:252-260`

```swift
let resumable = resumePoints(controller.state).filter { refreshed($0) != $0 }.map(refreshed)
...
[state.interruption?.point.item, state.lastPresented?.item].compactMap(\.self)
```

Sequence: deck A on stage, removed from the queue; the operator sets its notes side in the library; loop; `returnTo(A)`. The change finds nothing to edit, because the copy on stage is not looked at. When A leaves the stage that old copy becomes `lastPresented`, and nothing refreshes it until some later edit or library change.

Result: A starts with the old setting, so the audience sees the notes half again. The U4 report lists this as refreshed "once it is the last presented one"; it is not, unless another change follows.

Proof: verified (run). The library had `.right`; the player was asked for with `nil`; `isOutdated` was false while on stage.

Smallest fix: add `state.playback?.item` to `resumePoints`, and let `refreshResumePoints` update the item of the playback too. `loaded` is not touched, so the stage stays as it is and the deck is only marked outdated, as for one in the queue.

### 5. A deck can be started between the check and the delete in `remove`

`ShowSession+Library.swift:138-142`

```swift
if state.playback?.item.libraryPath == path { throw .onStage }
...
do throws(LibraryError) { try await library.remove(id) } catch { throw .library(error) }
```

Sequence: A was presented and has left the queue. `remove(A)` passes the check and waits for the library; the operator sends `returnTo(A)`.

Result: A is on stage and its file is deleted. A player that has not opened it yet fails and goes down the ladder. The spec accepts this gap for the show ("the badge rule catches it"), not for the stage. The gap is as long as the library's queue is busy, normally milliseconds.

Proof: verified (run, fake player): `remove` succeeded, phase `presenting`, file gone.

Smallest fix: keep the path in a `removing` set during the call, and refuse `goItem` and `returnTo` for it.

### 6. Two copies over a library that does not open both save to one file

`ShowSession.swift:188-189`

```swift
/// Whoever has the library has the show file too. While the library does not answer, nobody knows.
private var mayBelongToOtherCopy: Bool { status.library == .opening || status.library == .failed(.inUse) }
```

With `damaged`, `newerVersion` or `notWritable` nobody holds the lock, so the comment does not hold and a second copy is not noticed.

Proof: verified (run), a damaged `library.json`: both sessions had `isSaving` true; A saved 2 decks, one `freeze` in B left 0 in the file.

The spec chose to save in these cases, and a second copy is unusual. Smallest fix: a lock file of its own beside `show.json`, held while saving. If that is not wanted, correct the comment and record the case as accepted.

### 7. Two versions of one deck: the offer gets the older one's end policy

`Packages/PresenterCore/Sources/PresenterCore/ShowDraft+Edits.swift:36-39`

```swift
for item in items {
    if state.interruption?.point.item.id == item.id { state.interruption?.point.item = item }
    if state.lastPresented?.item.id == item.id { state.lastPresented?.item = item }
}
```

The match is by id only, and the session sends one refreshed copy for each of the two. If both are the same deck, the last one (from `lastPresented`) replaces both.

Sequence: A is presented; its end policy is set to `hold`; A is started again and removed from the queue while starting; the app ends. At the next launch both copies are refreshed.

Result: the offered deck has lost `hold`, so Next on its last slide leaves it.

Proof: verified (run): saved `hold`, offered `nil`.

Smallest fix: in `resumePoints`, leave out `lastPresented` when the interruption has the same id; the core then gives both the newer copy.

## Accepted by the spec, for the record

- The show file is read without a time limit. If that read hangs, `launch` does not return, the stage stays black, and commands are ignored. The spec chose this over saving an empty show over the real one. The library's 5 s limit does not help when both are on the hung volume. Reasoned, not run.
- If the library never answers, that run is not saved.

## Probed or read, and sound

- **The interrupted deck never starts by itself.** `StagePlan` gives only `goLoop` or `goSituational`; inputs are ignored on the loop. Read.
- **Main actor.** Opening, reading and writing run elsewhere; no file call is left on it except the path metadata that `PlayerFactory` allows. No modal, `try!` or `fatalError`. Read.
- **Late open.** The session subscribes before it reads `entries`, and nothing is started in between. Repeated changes for one entry arrive in order. A library that comes after `close` is closed. Read, and existing tests.
- **"Saving held until the library answers".** I followed the answer arriving before, during and after the load, and while a bad file is moved: each path reaches `startSaving`, unless the answer is `inUse`. Read.
- **`inUse` retry.** One attempt per 0.25 s, ends with the 5 s or with `close`. Read, and existing tests.
- **One saver:** one write at a time, newest state wins, a failed state never replaces a newer one. While failing: one attempt per 5 s and per new state, one log line. The temporary name is a UUID opened with `O_EXCL`, so two copies cannot share it, and it is deleted on failure. Read, and existing tests. A crash in mid-write leaves one small `show.json.new-…` that nothing deletes.
- **`inUse`:** the other copy's file is not written, moved or deleted while that copy runs. Read, and existing tests; see 1 for afterwards.
- **`remove`** covers loop, situational, queue, on stage and starting. A preloaded item is always one of the show's. The interrupted and last presented decks are not covered, as the U4 report says; the offer then has `isMissing`.
- **Snapshot:** still version 1. A file with the `interruption` key decodes in the core of `15972e6`. Verified (run).
- **New core test rows** check the resulting state, the save and what then starts. They lack the case of finding 7.
- **Log:** ids, case names, numbers and error codes only. Read.
- **Lifetimes:** the tasks for changes, opening and retry hold the session or saver weakly. A second `close` returns at once, before the first has finished saving, so the app must wait for the first.

## Checks

- Baseline in the copy: `PresenterSession` 65 tests passed, `PresenterCore` 136 passed.
- Probes: 7 in `PresenterSession`, 1 against the old core.
- `~/Library/Application Support/Presenter`: absent afterwards.

## Not checked

- A real kill, power cut, full disk or hanging volume; hangs were made with semaphores.
- Real players in findings 4 and 5 (fake players).
- macOS 14 and 15; `scripts/test.sh`, `scripts/check-app.sh` and the Xcode project.
- The inside of `PresenterLibrary` beyond open, close, `changes`, `remove` and `refresh`.

## Addendum after the approval panel, 2026-12-22

**Finding 3: withdrawn.** It needs the old process to go on after `close`. `close` is for quitting only, and `App/PresenterApp.swift` has no code yet that would keep the process. Once the process ends, neither the held write's later `rename` nor the waiting write can run (reasoned, not run). My probe kept both sessions in one process, which the app does not do. The `inUse` variant was not run.

**Finding 5: withdrawn.** The gap is real but short. Measured (run) during five 1.8 GB imports with checks repeated throughout, 67 s: 35 removals took 0.9 ms (median) to 12.6 ms (longest) from the call until the session had heard of them. A plain read of `entries` waited 0.15 ms (median), 8.4 ms (99th percentile), 386 ms (longest of 7978). Copies and checks run away from the library's queue; only renames and record writes run on it. No wait came near a second. One development Mac, internal disk; a slow or hung disk was not measured.

On the spec: line 84 accepts a change of "the show" during the removal and does not mention the stage. That case was not considered, rather than ruled out.
