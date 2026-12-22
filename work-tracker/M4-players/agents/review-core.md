# Review: M4 core part (`Player`, `PlayerCoordinator`, `Item.pdfNotes`, their use in `PresenterPlayers`)

2026-12-22, branch `feat/m4-8-factory` against `fix/m1-review`. Read-only; no source changed.

**Verdict: Ready.** No Blocking, no Should fix. Four Minor findings; none can stop a show or put a wrong picture on stage.

## Minor

### 1. Marking the next deck's notes side throws its preparation away and does not prepare it again
- `PresenterCore/PlayerCoordinator.swift:101-105`: `guard request.mode == .primary, ... held.item.pdfNotes == item.pdfNotes else { dropPreloaded(); return nil }`
- `PresenterCore/ShowDraft+Preload.swift:16-17`: `PreloadSlot(itemID: $0.id, libraryPath: $0.libraryPath)` / `guard slot != state.preload else { return }`. The slot does not contain `pdfNotes`, so the edit asks for no new preload.
- Sequence: a Beamer PDF is next and prepared; the operator marks it "notes right" (the remedy in spec question 5); the deck is started. The prepared player is stopped and a new one opens the file from nothing.
- Effect: the picture is right, only slower; the curtain covers the wait. No failure. Changing `kind` in the same way behaves the same (reasoned, not run).
- Evidence: **verified**, probe with the real controller and coordinator. Output: `preload C#2 notes=nil`, edit (nothing happens), go next: `stop C#2`, `start C#3 notes=right`. `C#3` was never preloaded.
- Smallest fix: when an edit changes `pdfNotes` or `kind` of the held item, the core cancels and preloads again. This touches the M1 reducer and the saved slot; accepting it and noting it in the spec is also reasonable.

### 2. An item whose path is refused is reported as "format not supported"
- `PresenterCore/PlayerCoordinator.swift:50`: `.failed(reason: PlayerError.unsupported.reason)` (line 83 for preload) is used for every nil from the factory.
- `PresenterPlayers/OwnPlayerFactory.swift:40`: `else { return refuse() }`, and `refuse()` returns nil. The spec's table says `failed`, "file missing" for such a path.
- Sequence: a normal PDF whose library entry is a link leading outside the library. The operator reads "format not supported" and looks at the wrong thing. The fallback itself works.
- Evidence: **verified by reading**, not run; the U8 report states the same difference.
- Smallest fix: let the factory return a reason with its refusal, or record the difference in the spec.

### 3. The end-to-end test's "muted" output is unmuted for the first player
- `ShowRunTests.swift:16`: `/// Stands for the output window: mutes what it is given`, line 29 `player.isMuted = true`. The coordinator then runs `current?.player.isMuted = cover != .none` (`PlayerCoordinator.swift:41`) for the `setCover(.none)` that ends the first start from an empty stage.
- Effect: tests only. The spec's "All test players are muted" and U8's "every player is muted" are not true for the first loop video. It is silent today only because the clip has no sound track; a clip with sound would play aloud. For M2: a mute set in `attach` does not last, because the coordinator owns `isMuted`.
- Evidence: **verified**, probe in a copy of the test: `loop muted after start: false`, audio tracks: 0; the second player stays muted.
- Smallest fix: correct the comment, or mute again in `RecordingOutput.handle` on `setCover`.

### 4. `PlayerFactory`'s comment promises more than the factory does
- `PlayerCoordinator.swift:2`: `/// Returns at once and touches no file.` `OwnPlayerFactory.swift:45,48` calls `resolvingSymlinksInPath()` and `destinationOfSymbolicLink(atPath:)` for each path component, on the main thread.
- Effect: none on a local disk. On a network or sleeping external volume these calls could wait, and the show with them (**reasoned, not run**).
- Smallest fix: say "opens no file; may read path metadata, so the library must be on a local disk".

## Checked and found sound

**Tests.** `swift test`: `PresenterCore` 112 passed, `PresenterPlayers` 100 passed.

**Random run** (temporary, outside the repository): real `ShowController` and `PlayerCoordinator`, fake players, 1,500 shows of 60 steps, 90,000 steps. It mixed operator commands, clicker presses, show edits (path, notes, policy, removed items, no loop), player failures and ends, preloads that finish, fail or hang, timers firing at random, a factory returning nil 15 % of the time, and events sent from inside `start` and `next`. After every step these held:
- the player on stage is the one the core believes is on stage, in the right mode; `attach` and `detach` pair up;
- at most one other live player exists, and it is the core's current preload with the same path: nothing leaks;
- no player is started twice or after `stop`;
- mute equals "stage covered"; the output's cover equals the core's;
- while a deck is showing and has not ended, the curtain is open and the core's position equals the player's.

The run can see faults: with "drop without stop" it reported 2,189 issues, with the mute line removed 17,176.

**By reading, and by the existing tests:**
- Every `ShowEffect` case is handled; there is no `default` that could hide a new one.
- Staleness: events are dropped by playback id in the coordinator and again in the core; a dropped preload is recognised by object identity, also when the same item is preloaded again.
- Re-entrancy: `ShowController.send` queues events sent from inside an effect, so the failure ladder is a loop, not recursion. With no player at all it ends in black after 6 failures with 6 notices, one per attempt.
- Late `preload()`: harmless on a playing `PagedPlayer` or `VideoPlayer`, `.stopped` on a stopped one.
- Timers: cancellation is checked after the sleep with no suspension before the send, so a cancelled or replaced timer cannot fire. Tasks hold the coordinator weakly; a sleep may outlast it but then does nothing. Durations are limited by `Show.normalized()`, so no NaN or infinity reaches `Task.sleep`.
- Traps: no forced unwrap, `try!` or index access in the two new core files.
- Snapshot: `pdfNotes` is optional and left out when nil; the golden files and the round trip are covered by tests; version 1 stays right.
- Concurrency: compiles in Swift 6 mode; the main-actor conformance needs a recent compiler (known, U2).
- Core imports: `Player.swift` and `PlayerCoordinator.swift` import nothing.

**Remote-controlled engines (reasoned, not run).** I found no contract rule an engine cannot meet. All calls return at once and answer by event; `failed` is allowed at any time; the core times out a slow start. An unknown `isAtEnd` can be sent as false: the core passes Next on, and the engine's `ended` leads to the end guard or policy. The engine must itself hold back a second fast Next while the last slide is still coming, and must order `stop` before the next player's start in the same application.

## Not checked
The players' own internals (other reviewers), a real display or sound, macOS 14 and 15, real engines.
