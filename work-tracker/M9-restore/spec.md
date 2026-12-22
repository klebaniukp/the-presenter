# M9 spec: the show session (restore, save, follow the library)

Status: proposed. Planner, 2026-12-22, base `6de415d`.

Labels: **verified (read)** = read in the deciding code; **verified (run)** = run in a throwaway prototype outside the repository (core change, session and four tests against the real library and players); **reasoned** = inferred; **not verified** = open. The prototype proves the approach, not the units: it lacks the parts marked † below.

## Goal and non-goals

Goal: one headless object that brings the last show back at launch, always gets a stage up, keeps the show in step with the library, and saves on every transition.

Non-goals, left for later:

| Left | For |
|---|---|
| Resume prompt, notices, "Try again" button, any text except one badge line | M8 |
| Creating the session in `App/` (without a window it would play the loop's sound unseen) | M2 / M8 |
| Output window, displays, curtain | M2 |
| Engine watchdog and engine relaunch | M9 part 2, after M5 and M6 |
| Relaunch of Presenter after a crash (login item or agent), and a crash-loop counter for it | M9 part 2 |

## Current behaviour

| Step | Today |
|---|---|
| Write the snapshot | The core emits `.persist` with the new state on every change; `PlayerCoordinator` passes it to `StageOutput`. **Nobody saves it.** `ShowStateStore` is used only by tests (verified, search) |
| Where | Nowhere decided. `ShowStateStore.save` is atomic (`Data.write(.atomic)`) but fails if the folder is missing (verified, read and tests) |
| Damaged or newer file | `load` moves it aside under a unique name and says which it was (verified, tests) |
| Restore | `ShowSnapshot.decode` gives a state with an empty stage, the queue anchor, `lastPresented` and `interrupted`. It drops whether loop or situational was on, the cover and the save date (verified, read; M1 review F5 left this to M9) |
| Pending resume | **Gap:** `interrupted` is not in `ShowState`. As soon as the loop starts after a restart, the next save erases it, so a second crash before the operator answers loses the offer. A deck that was only starting is lost entirely (verified, read) |
| Start the stage | `ShowController(state:handler:)`, `PlayerCoordinator(factory:output:)`, then `coordinator.controller = controller`. The coordinator holds controller and output weakly, so someone must own them (verified, read) |
| Refresh | `LibraryEntry.refresh(item)`; nil for another path. Nobody calls it |
| Edit while the stage is empty | `.showEdited` gives only `persist` and `log` (verified, read) |
| `resumeUnfinished()` | Cannot throw. A bad file shows in its entry; one that ended the app twice is not retried (verified, read) |

## Design

**Where: a new package `Packages/PresenterSession`**, depending on `PresenterCore` and `PresenterLibrary`; its tests also use `PresenterPlayers`. Reasons: `App/` has no test target and `scripts/test.sh` runs packages only (verified, read); `PresenterLibrary` does not know the show; the core may import Foundation only. The factory is passed in, so the package needs no players at run time and M5/M6 can pass a combined factory. No AppKit import in its sources (import guard test).

Adding it: `scripts/test.sh` finds it by itself. There is no `project.yml`; `Presenter.xcodeproj/project.pbxproj` needs six entries copied from `PresenterLibrary` with ids `…2006`, `…2106`, `…2206`. Verified (run): with these, `scripts/check-app.sh --no-launch` builds and passes in a copy.

**One main-actor owner.** `ShowSession` is `@MainActor @Observable`. It owns controller, coordinator and a private `StageOutput` that takes `.persist` (saver) and `.log` (log, and `state` for the UI, as every event ends with `.log`), and forwards everything else to the caller's output. Library opening, loading and saving run elsewhere and are awaited.

**All show edits go through `edit`.** It reads the current show, applies the change, refreshes every item from the latest known entries and sends one `.showEdited` if something differs. It does not suspend, so an operator edit and a library change cannot overwrite each other, and an item made from an old entry is corrected when added.

### Launch order

1. Open the library, for at most 5 s. On `.inUse`, try again every 0.25 s within that time† (a process just killed may still be exiting).
2. Load the show file off the main actor. No time limit: giving up would bring up an empty show and then save over the real one.
3. Create the controller. If the library is open, refresh all items. `isRunning` becomes true; before that, commands and edits are ignored and logged†.
4. Start the stage (table below).
5. When the stage has first left `.transitioning` (each start has a time limit, so this always comes), or at once if it is empty, call `resumeUnfinished()`.

If step 1 runs out of time, launch goes on without a library. When the open finishes later, the same code attaches it: subscribe, read `entries`, refresh, one edit, then step 5. Verified (run), with a one-second stall.

### What goes on stage

The deck is **never resumed by itself**: it is offered. The stage gets what is safe:

| On stage at the last save | Started now |
|---|---|
| Situational | Situational, if the show still has it, else loop |
| A deck, showing or starting | Situational if armed, else loop (the ladder of issue #6, default 6) |
| Loop, or nothing | Loop |
| Loop or situational **that was still starting**† | Not that one again: it may be what ended the app. Situational goes to loop; loop leaves the stage black until the operator acts |
| No loop in the show, or no show | Black |

If the output was black, `.input(.black)` follows in the same turn, so the stage stays black over the running item (verified, run: covers sent are `none`, then `black`). A freeze is not restored: its picture is gone.

The "still starting" rule is best effort: the save is written after the start, so a very fast crash can beat it (reasoned).

### Resume at slide N, as data

The core keeps an `interruption` in the state, so it is saved with everything else. It is set by restore, survives further crashes, and ends when any deck starts or the operator dismisses it. `session.offer` adds the item as the show has it now. The prompt sends `.returnTo(id, slide:)` or `.dismissResume`. The player clamps the slide. If the deck fails, the usual ladder applies.

### Library changes while running

| Event | Result |
|---|---|
| `.changed(entry)` | Remember it, `edit` with no change. Progress ticks change no item, so nothing is sent |
| `.removed(id)` | Forget it, `edit`. Its items stay, with a red badge: "This file is no longer in the library." The stage is not touched |
| Item of a restored show without entry | The same badge. Not dropped: that would change the operator's queue silently, and an entry with an unreadable record may still play |
| Library not open | Items stay as saved, and play as saved |

`session.remove(id)` is the only way M8 deletes an entry. It refuses while the show or the stage uses the entry. If the show changes during the removal, the badge rule catches it.

Verified (run): after an entry was deleted under a running show, the loop went on, and the already prepared deck still started. So stopping anything would only do harm.

### Saving

- **File:** `Application Support/Presenter/show.json`, beside the `Library` folder, not in it: a library that will not open must not take the show with it. Mode and folder made as needed (0700).
- **Writer:** `ShowSaver`, a serial queue holding only the newest state. `save` returns at once. After a write, sync the file† (`.atomic` is not known to sync; not verified).
- **Failure:** keep the state, log once, `isSaving = false`, try again every 5 s and with each new state. The show goes on.
- **Second copy running (`.inUse`):** play, but do not save and do not move the file aside† (read it with `ShowSnapshot.decode`): it belongs to the other copy. Saving starts if the library opens later.
- **Saving starts after another copy may have had the file:** read it again first. Unchanged or gone: save. Damaged: move it aside. Another show in it, and nothing edited here: take that show (`status.otherShow = .taken`; the stage goes on). Edited here too: keep a copy of it as `show.json.replaced-…` (`.keptAside(url)`), then save. If it cannot be kept, do not save, and try again every 5 s.
- **Leftovers:** a crash inside a save leaves `show.json.new-<UUID>`. The copy that has the library open removes files of exactly that name, before its own first save. Never with `.inUse` or another failure: they may be another copy's save in progress.

## Contracts

Core (U1):

```swift
// ShowState.swift
/// A deck that was on stage or starting when the last run ended. Saved until a deck starts or it is dismissed.
public struct Interruption: Codable, Equatable, Sendable {
    public var point: ResumePoint
    public var savedAt: Double // seconds since 1970
    public var wasStarting: Bool // the audience had not seen it
}
// ShowState: public internal(set) var interruption: Interruption?   (optional key, file version stays 1)

// ShowSnapshot.swift
public struct RestoredShow: Equatable, Sendable {
    public let state: ShowState
    public let savedAt: Date
    public let source: ContentSource? // on stage or starting at the last save; nil: nothing
    public let wasStarting: Bool
    public let cover: Cover
    public var interrupted: ResumePoint? { state.interruption?.point }
}
// restore: a saved deck makes a new interruption; otherwise saved.interruption is carried over.
// OperatorCommand: case dismissResume     (ignored(.unavailable) if there is none)
// begin: if source == .item { state.interruption = nil }
// resolve: also finds interruption.point.item, before lastPresented
```

Session (U2 to U4):

```swift
public struct SessionPlaces: Sendable {
    public var libraryRoot: URL, showFile: URL
    public init(libraryRoot: URL, showFile: URL)
    public static func standard() throws -> SessionPlaces // from Library.defaultRoot(); makes nothing
}

public struct SessionStatus: Equatable, Sendable {
    public enum Library: Equatable, Sendable { case opening, open, failed(LibraryError) }
    public var isRunning: Bool
    public var library: Library
    public var show: ShowLoadResult? // nil until loaded
    public var isSaving: Bool        // false: the last write failed, or another copy runs
}

public struct ResumeOffer: Equatable, Sendable {
    public let item: Item; public let slide: Int; public let savedAt: Date; public let wasStarting: Bool
}

public enum RemovalError: Error, Equatable, Sendable { case onStage, inShow([ItemID]), library(LibraryError) }

@MainActor @Observable public final class ShowSession {
    public init(places: SessionPlaces, factory: any PlayerFactory, output: any StageOutput)
    public private(set) var state: ShowState
    public private(set) var status: SessionStatus
    public private(set) var library: Library?  // for import, rename, recheck, thumbnails; not for remove
    public var offer: ResumeOffer? { get }
    public func launch() async                 // once; returns when the stage has been told to start
    public func openLibrary() async            // "Try again"; does nothing if open or opening
    public func send(_ command: OperatorCommand)
    public func send(_ action: InputAction)
    public func edit(_ change: (inout Show) -> Void) // not from inside a StageOutput call
    public func remove(_ id: LibraryID) async throws(RemovalError)
    public func close() async                  // at quit: last save, then the library, together at most 2 s
}
```

Internal initialiser for tests: `open: @Sendable (URL) async throws(LibraryError) -> Library`, `write: @Sendable (ShowState) throws -> Void`, `openSeconds`, `retrySeconds`, `sleep` for the coordinator.

```swift
final class ShowSaver: Sendable {
    init(retrySeconds: Double, write: @escaping @Sendable (ShowState) throws -> Void,
         failing: @escaping @Sendable (Bool) -> Void) // on change only, any thread
    func save(_ state: ShowState)   // returns at once
    func flush() async -> Bool      // true: nothing left to write
}
```

**Lifetimes.** The session holds the caller's output strongly. The task reading `changes()` holds the session weakly. The library is opened at most once per run with success (a second open deletes old asset folders). A library that arrives after `close()` is closed at once.

**Log**, category `session`, ids and numbers only, never titles, paths or failure reasons: each launch step with its duration and outcome; what was started and why; offer made, taken, dismissed; every `LogEntry` (event name, item or playback id, slide, phases, outcome; `showEdited` as "edit"); edits caused by the library; removals refused; first failure and recovery of saving; close.

## Failure branches

| Case | Stage | Status |
|---|---|---|
| Library `.inUse` after 5 s | Saved show plays; not saved | `failed(.inUse)`, `isSaving` false |
| Library `.damaged`, `.newerVersion`, `.notWritable` | Saved show plays (playing needs no lock); saved as usual | `failed(…)` |
| Library open hangs | As above; attached if it comes later | `opening` |
| Show file missing | Black, empty show | `nothingSaved` |
| Show file damaged or newer | Black, empty show; file kept aside | `unreadable(…)` |
| Same, and it cannot be moved | Same; the next save replaces it | `movedTo: nil` |
| Loop's file missing or broken | Safe mode, else black | Core notice, red badge |
| Loop crashed the app while starting | Black, no repeat | `source`, `wasStarting` logged |
| Item cannot open | Ladder: safe mode, situational, loop, black | Core notice |
| Unfinished check fails | Not affected | In the entry |
| Saving fails | Not affected | `isSaving` false, retried |
| `launch` or `close` called twice | Second call does nothing | |

Verified (run): `.inUse`, `.damaged` and `.newerVersion` libraries, a newer show file, the stalled open and the save retry. The others: reasoned.

## Risks

1. **Late or repeated opening deletes old asset folders while a player may be reading one.** Only a deck playing in safe mode from a folder the library has since replaced; it would drop down the ladder. Rare, accepted.
2. **The file checks run in the app and can crash it** (issue #61). They start only after the stage is up, and at most twice per file.
3. **A deck or loop that crashes the app after it is showing** is started again at every launch if it is the loop. Bearable while relaunch is manual; automatic relaunch needs a counter first.
4. **M8 bypassing `edit` or `remove`** would bring back lost updates and deleted files. The controller is therefore private; `library.remove` is still reachable, so the comment and M8's review must hold it.
5. **Two copies over a library that does not open** (`.damaged`, `.newerVersion`, `.notWritable`): nobody holds the lock, so both save to one file and the last one wins. Unusual, accepted, no lock file.
6. **Writes left behind by `close`** (it gives up after 2 s) can still land while the process lives. Harmless as `close` is for quitting only. If the app ever keeps running after `close`, this needs another look.

## Units of work

Each is one pull request, stacked in this order; U1 and U2 can run in parallel. Accepted when `swift test --package-path Packages/<package>` and `scripts/test.sh` exit 0 without new warnings. Tests use temporary folders, muted players and never `Library.defaultRoot()`.

**U1, core: what was interrupted** [opus/low]. Branch `feat/m9-interruption`. Owns `ShowState.swift`, `ShowSnapshot.swift`, `ShowEvent.swift`, `ShowDraft+Commands.swift`, `ShowDraft+Transitions.swift`; `PersistenceTests`, `TransitionTests`, `InvariantTests`.
Tests: source, start flag, cover and date for every restore column; interruption kept over a second save and restore with the loop on; replaced by a newer one; ended by any deck start, not by loop or situational; dismissed; a deck removed from the queue while starting can be resumed; old golden files still decode; a new golden file with the key. Walk: no interruption once a deck has started. Verified (run): with this change all 128 core tests pass after editing only `PersistenceTests`.

**U2, package, saver, log** [sonnet/high]. Branch `feat/m9-session-package`. Owns `Packages/PresenterSession/` (`Package.swift`, `SessionPlaces.swift`, `ShowSaver.swift`, `SessionLog.swift`, their tests, import guard), `project.pbxproj`, the module list in `CLAUDE.md`. Also `scripts/check-app.sh --no-launch` passes.
Tests: newest state wins; writes never overlap; failure told once, retried, recovered; `flush` with nothing, with work, while failing; missing folder made; `save` returns while a write is blocked; no log line holds a title, path or reason, for every event kind. `standard()` is not tested.

**U3, launch** [opus/medium]. Branch `feat/m9-launch`, on U1 and U2. Owns `ShowSession.swift`, `SessionOutput.swift`, `StagePlan.swift` (pure function from `RestoredShow` to commands), `LaunchTests`, `StagePlanTests`. Contains `launch`, `send`, `offer`, `edit` with the refresh rule, and the first library open.
Tests with fake players and an injected `open`: every row of "What goes on stage"; every launch branch of "Failure branches"; order (refresh before the first `makePlayer`, `resumeUnfinished` after the first settled stage); commands before `isRunning` ignored; the offer in each case; `.inUse` neither saves nor moves the file; the main actor answers while `open` is blocked.

**U4, following the library** [opus/medium]. Branch `feat/m9-follow-library`, on U3. Owns `ShowSession+Library.swift`, `FollowTests`; edits `ShowSession.swift`. Contains the change stream, `openLibrary` retry and late attach, `remove`, `close`.
Tests with a real library in a temporary root: a check finishing gives one edit; progress gives none; an operator edit between two library changes keeps all three; an item from an old entry is corrected; removal refused on stage and in the show, allowed otherwise; entry removed directly gives the badge and leaves the stage alone; late open attaches once; library arriving after `close` is released (it can be opened again); session is freed after `close`.

**U5, crash and restart** [sonnet/high]. Branch `test/m9-restart`, on U4. Test files only: `RestartTests.swift`. Real library, saver and `OwnPlayerFactory`, small PDFs.
A crash is a copy of both folders taken while the first session still runs, then a new session on the copy. Cases: deck at slide 3 gives loop plus an offer for slide 3, and `returnTo` shows slide 3; crash again before answering keeps the offer; a show naming `assets-1` after `recheck` made `assets-2` starts with `assets-2`; crash during a check, finished after restart; crash under black; damaged show with a good library; good show with a damaged library. Verified (run): the first, the third and the last, plus black after a normal close. Launch to loop took about 10 ms with one small PDF, no evidence for real decks.

## Questions

Work continues on the defaults.

1. **After a crash mid-talk, resume by itself or ask?** Default: ask, with the loop (or armed situational) on stage. Resuming a deck that caused the crash would repeat it, and a launch the next morning would put yesterday's deck up. Alternative: resume by itself if the last save is under a minute old; the data allows it.
2. **Start the loop by itself at every launch?** Default: yes, also after a normal quit. Alternative: only when the operator presses start.
3. **Black at the crash: stay black?** Default: yes.
4. **An item whose file is gone: keep it in the queue with a red badge?** Default: yes. When its turn comes it falls to the loop, as in issue #6, default 6.
5. **A loop that was starting when the app ended: leave the stage black?** Default: yes, one click starts it. The cost is a black stage if the app was quit within that moment.

## Not verified

- A real process kill or power cut: the tests copy folders instead. Whether `.atomic` syncs to disk.
- Anything the audience sees: covers and curtain at launch need M2. The prompt and the edit path under real use need M8.
- Restoring PowerPoint and Keynote decks beyond their safe copy (M5, M6).
- macOS 14 and 15: the prototype ran on the development Mac only.
- "Within seconds" with real decks and a large library.
