# M1 review: models, controller, persistence

Reviewed at `47286ec`. Paths are relative to `Packages/PresenterCore/Sources/PresenterCore` unless stated.
All probes ran in a copy of the package outside the worktree; the copy has been deleted.

**Verdict: Ready after fixes.** No blocking findings. Two should be fixed (F1, F2); five are minor.

Notation: loop `L`, situational `S`, queue `A, B, C`. `A@4` = deck A on slide 4.

## Blocking

None.

## Should fix

### F1. Restore replaces the last deck the audience saw with one that was only starting
`ShowSnapshot.swift:39-42`
```swift
if let playback = saved.playback, playback.source == .item {
    interrupted = ResumePoint(item: playback.item, slide: playback.position.slide)
    state.lastPresented = interrupted
}
```
`saved.playback` also returns a deck that is still starting. While the app runs, a deck that never appeared is not
recorded in `lastPresented`: `releaseContent` sets it only for content that was showing.

Sequence: A is on slide 4, the operator removes A from the queue, then starts B. The app crashes while B is starting.
After the restart the operator goes to the loop, then asks for "return to A, slide 4".

| | `lastPresented` after goLoop | `returnTo(A, 4)` |
|---|---|---|
| Same steps without the crash | A@4 | handled |
| With the crash | **B@1** | **ignored, unavailable (unknown item)** |

If A is still in the queue, `returnTo` works, but the remembered slide 4 is still lost.
The saved file holds the right value (A@4); restore discards it. The test row for column T in `PersistenceTests.swift:28`
expects the overwrite, and no row has an earlier deck before the starting one.

Fix: overwrite `lastPresented` only when the saved content is `.showing`, and still report `interrupted`. One catch: a
deck that was starting and is no longer in the queue is found today only through `lastPresented`, so either accept that
rare case or keep the interrupted item findable.
Evidence: `verified`, probe output:
`live goLoop -> A@4 | restore+goLoop -> B@1`, `returnTo(A,4) live: handled restored: ignored(unavailable)`.

### F2. The resume slide of a starting deck can become slide 1
`ShowSnapshot.swift:40` (quoted above) with `ShowDraft+Player.swift`, the arm for `(.transitioning, .positionChanged)`:
```swift
transition.to.position = position
```
A starting deck's requested slide is held only in `position`, and any report made before `started` overwrites it.
The spec expects such early reports (contract 1: "Position reports before it do not open the curtain").

Sequence: `returnTo(A, 7)`; the player opens the deck and reports slide 1 before it jumps to 7; the app crashes.
`interrupted` is A@1. It should be A@7. With no crash the same loss occurs: if the start then times out, the retry in
safe mode starts at slide 1, not 7.

Whether real players report slide 1 first is not known until M5 and M6. The second half is in the reducer, which another
reviewer covers; the cause is the same. The state table has this behaviour as a cell (`to A5`), so the tests require it.

Fix: do not let reports made before `started` change the slide of a starting deck.
Evidence: `verified`: `before report: A@7 after positionChanged(1) while starting: A@1 live timeout -> 1`.

## Minor

### F3. `load`'s comment promises something the code does not ensure
`ShowStateStore.swift:18` and `:25-27`
```swift
/// Never throws: an unreadable file is moved aside, so the next save cannot destroy it.
let aside = fileURL.appendingPathExtension("unreadable-\(Int(now.timeIntervalSince1970))")
let moved = (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil
```
Confirms and sharpens coder item 2. Two ways it fails:
- **Name taken.** Two unreadable files loaded with the same whole second: the second is not moved (`movedTo: nil`), and
  the next save destroys it. `verified`: `second movedTo nil`, `'two' still on disk: false`. An unwritable folder is not
  a second route: the save fails there too, as the existing test shows.
- **A save during `load`.** `load` reads the bad file, a save replaces it, and `load` then moves the good new file
  aside. `verified`: 35 of 3000 rounds of one `load` racing one `save`. It needs the app to save before `load`
  returns; the U9 report says not to, but the type is `Sendable` and its comment does not say so.

Both need unusual timing. Fix: make the aside name unique (for example, add a UUID), and state on `load` that it must
finish before the first save.

### F4. A saved file with `lastToken` at its maximum restores, then the next start crashes
`ShowSnapshot.swift:37`
```swift
state.lastToken = saved.lastToken
```
Confirms coder item 1. `verified`: a version 1 file edited to `"lastToken":18446744073709551615` loads as restored, then
`goLoop` ends the process with signal 5. The app cannot reach that number itself, so it takes a damaged or edited
file. The security reviewer owns the attack side. Fix: treat an implausibly large token as `corrupt`.

### F5. Restore does not tell the app what was on, except for a deck
`ShowSnapshot.swift:8-11`
```swift
public let state: ShowState // nothing on stage yet: the app sends `returnTo` or `goLoop`
public let interrupted: ResumePoint? // set when a deck was on stage at the last save
```
The file stores all of this, but `decode` drops it, and there is no other public way to read it:
- Situational on stage: `interrupted` is nil, exactly as for the loop. Following the comment (`goLoop`), the audience
  gets the loop instead of the situational. The restored results for the two cases compare equal.
- Deck under black: the result equals that of the uncovered deck, so `returnTo` shows a slide the speaker had hidden.
- `savedAt` (coder item 4) is not returned either.

M9 asks to "restore last show state" and "restores output within seconds". No stored-format change is needed, so this
can wait for M9 if it is recorded there. Fix: also return the saved source, cover and date.
Evidence: `verified` for the first two (restored values compared equal; cover after `returnTo` is `none`).

### F6. An id used by both the loop and the queue makes the loop take over the queue's item
`Show.swift:38`
```swift
copy.queue = queue.filter { seen.insert($0.id).inserted }
```
Only repeats inside the queue are removed. When the loop is showing and a queue item has the same id but other content,
any `showEdited`, even with an identical show, replaces the loop's item on stage with the queue's copy
(`ShowDraft+Edits.swift` searches the queue first). The picture does not change at once, but if the loop then fails,
safe mode shows the queue item's images. `verified` for the swap: `loop L`, then `after no-op edit QUEUED loop`; the
safe-mode consequence is `reasoned, not run`. It needs the app to reuse one id for both places and then change one copy.
Fix: look the item up by its source, or state that ids must be unique across the whole show.

### F7. Three test gaps: wrong code passes the whole suite
`verified`: each change was made alone, then all 72 tests passed.

| Change made | What is not tested |
|---|---|
| `ShowController.swift:25`: `pending.removeFirst()` to `removeLast()` | The documented order of events sent while effects run. `reentrantSend` never has two events waiting, though its comment says "in the order sent" |
| `ShowController.swift:26`: `state = step.state` moved after the effects loop | That `controller.state` is already the new state when the handler runs; `effectsInOrder` checks only the parameter |
| `ShowSnapshot.swift:34`: restored show left un-normalised | The spec's "Fixed by `Show.normalized()` on every way in", for the file |

The current code is right in all three. Fix: a handler that sends two different events from one effect and compares
`controller.state` with the parameter, and one restore row with a repeated queue id.

## Checked, no finding
- **Late events after restore.** Tokens carry on, so old player and timer ids are stale.
- **Non-finite durations.** NaN and both infinities, through `ShowState(show:)` and `showEdited`: normalised, and
  encoding succeeds. These are the only two `Double`s in the state.
- **Large queues.** Release build, 100,000 items: `normalized()` on 200,000 entries 35 ms, one edit 25 ms,
  `item(after:)` 1.2 ms. 10,000 items took 1.6 ms, 2.2 ms and 0.02 ms. No sign of quadratic growth.
- **Controller.** Three events sent from inside one effect were applied in order, none lost. Dropping the last outside
  reference from a handler mid-run was safe: all events finished, then the controller was freed.
- **Golden files.** Both together give every stored field a value, and the coder's rename mutation fails them. Adding an
  enum case or an optional field passes, which is right for reading old files. An older build reading a new case
  reports `corrupt`, not `newerVersion`, unless the version is raised.
- **Coder item 3** (missing optional field accepted): not a defect. It is what lets optional fields be added; the golden
  test catches a rename.

## Runs
- Unmodified package copy, before and after the mutations: 72 tests passed.
- With 9 temporary probe tests: 81 passed. The trap in F4 was run separately.
- Six mutations: the three in F7 passed, as did the two harmless additions; removing `isFinite` from the timeout check
  was caught.

## Not checked
macOS 14 and 15, power loss during a save, non-APFS volumes, real players.
