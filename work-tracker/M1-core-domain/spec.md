# M1 spec: `PresenterCore`

Planner, 2026-12-22. Labels: **verified** = I ran it in a scratch package on this Mac (Swift 6.4, tools 6.0, macOS 14 target; deleted afterwards); **reasoned** = inferred; **not verified** = open.

The code blocks below are the design. They were compiled and exercised together, and the state table is their printed output, not a hand-written guess. Developers type them in unit by unit and write the tests listed; a deviation goes in `decisions.md` with its reason.

The fixes of the M1 review (`agents/fix-review-report.md`) changed the design table, contracts, state table and edge cases below. The code blocks under "Units of work" are the design as first built and were not rewritten: where they differ, the sources are right.

## Goal and non-goals

Goal: a pure Swift package that decides what the stage does next, for every input, operator command, player event and timeout, with tables that prove it.

Non-goals: the `Player` protocol and real players (M4 to M6), real timers, windows and curtain (M2), clicker mapping and debounce (M3), library paths on disk (M7), UI (M8), the "resume?" prompt and engine watchdog (M9).

## Current behaviour

No product code. P0.0's spec creates `Packages/PresenterCore` with `PresenterCoreInfo.swift`, Swift Testing tests and an import guard that allows only `Foundation`. M1 starts after P0.0 U1 is available; stack U1 on that branch if it is not merged. The commands below assume the package root `Packages/PresenterCore`.

## Design

| Decision | Reason | Rejected |
|---|---|---|
| Pure function `ShowReducer.reduce(state, event) -> ShowStep(state, effects, outcome)` | Every row is testable without players, tasks or time; a hung engine cannot block it | Actor calling players: `await` inside a transition lets a second Next interleave, and tests need fakes and timing |
| Effects are data; `ShowController` only passes them to a `ShowEffectHandler` | M4 writes the handler that maps them to `Player` | Defining `Player` in M1: its shape depends on spikes S2 and S3. The contract it must satisfy is fixed here |
| `ShowController` is a non-`Sendable` class with synchronous `send`; the app keeps it on the main actor | Order of presses is the order of calls. Separate `Task`s into an actor do not promise that (reasoned). A `@MainActor` handler with an isolated conformance compiles and works (verified) | `actor` |
| **Content and cover are separate.** Content: `empty`, `transitioning`, `showing`. Cover: `none`, `black`, `frozen` | Black and frozen remember what to resume because nothing underneath is touched. A deck can start, fail and recover under black | `black(previous)` and `frozen(previous)` nested in each other |
| `ShowState.phase` derives the work plan's six states | The plan's vocabulary stays for UI and logs | |
| Each start has a new `PlaybackID`; player events carry it; any other id is ignored as `stale` | Late events from a stopped player cannot move the show | Comparing item ids: the same item can be started twice |
| Time is an effect (`startTimer`) and an event (`timerFired`). Core holds no clock | Replaces the injected clock: tests just send the event. Used for the end guard and start timeouts | `context.now` plus a clock |
| `begin` is the only way to start content and always starts a timeout | Every transition exits by `started`, `failed`/`ended`, timeout or an operator command | |
| Failure ladder: item, item safe mode, situational (if armed), its safe mode, loop, its safe mode, empty (black) | Strictly downwards, so at most 6 timeouts and never a cycle. It never starts the next speaker by itself | |
| The old player is stopped when a transition begins, behind the curtain | At most one live player plus one preload; two PowerPoint shows at once is untested (S5) | Keep the loop running until the deck is up: nicer, can be added in `begin` after S5 |
| Playback holds a copy of its `Item` | A removed item keeps playing and can still recover | |
| `queueAnchor` = last queue item started; "next" is the one after it. If removed, it steps back to the nearest earlier item still queued; if that item is still on stage or starting and is put back, it is the anchor again. A start the operator cancels before it was visible does not count: the anchor returns to what it was (kept in `Transition.anchorBefore`). A start that fails does count | Survives edits and reordering; no speaker is skipped unseen | Index into the queue |
| `lastPresented` = item and slide of the last deck left; a deck that was never visible is not recorded | Serves "return to slide N" and crash recovery | |

Added to the plan's lists, with reasons: player event `started` (the plan has no signal for "slide 1 is visible"), command `confirmEnd` (the operator confirm), events `timerFired`, `showEdited`, `preloadFailed`.

**Two ways a deck ends.** Next while `position.isAtEnd` is caught by the core and not sent to the player. If the player cannot know (PowerPoint), the press is sent and the player reports `ended`. Both reach the same policy code. With the end guard on, the press that caused `ended` counts as the first press; a repeated `ended` never confirms the guard.

## Contracts

For later milestones (put these in the M4 brief):

1. `started` means the requested slide is really visible behind the curtain. Position reports before it do not open the curtain and do not change the requested slide, which a safe-mode retry and the resume point use. Only their slide count is kept: it is true whatever the slide, while `isAtEnd` belongs to the reported slide.
2. `Position.slide` is 1-based and counts slides in file order. Safe-mode images use the same numbering, hidden slides included, or crash recovery shows the wrong slide.
3. `isAtEnd` means "the next Next would end the deck", so with builds left on the last slide it is false. If unknown, leave it false and send `ended`. The core clears it itself when it sends `previous` or `goTo`, so a Next that arrives before the position report goes to the player.
4. `ended` and `failed` may arrive at any time, twice or late.
5. The handler returns at once. It must not wait for a player. Effects are handled in order.
6. `showCurtain(.asSeen)`: cover the output with a still of what the audience sees now, including black. `.lastFrame(id)`: that player's last frame. Both can repeat. `setCover` is a separate layer above the curtain.
7. `stop` for an unknown player and `cancelTimer` for a fired timer do nothing.
8. `start` uses the preloaded player when the item id matches, otherwise loads cold. If the item's player inputs (`Item.playerInputs(for: .primary)`) have changed since the preload, `cancelPreload` comes before `start`. `start` during a preload must not wait for ever; the timeout covers it.
9. `loops == true` for loop and situational. If such a player still sends `ended`, its last frame stays; there is no restart cycle.
10. The core puts no timeout on `send`. A player that hangs on Next must report `failed` itself (M5, M6, M9).
11. `log` carries the whole event. The backend logs ids only, never titles, paths or failure reasons, and adds the timestamp.
12. `persist` means "save the state passed with this effect", off the main thread; when saves pile up only the newest matters.

**Persistence.** Envelope `{version, savedAt, state}`, sorted keys, version 1. Saved whenever the state changes, slide changes included. 100 items are 24 KB and take under 1 ms to encode in a debug build (verified). Restore keeps the show, queue anchor and last deck, puts nothing on stage, and reports `interrupted` (item and slide) if a deck was on or starting. For a deck on stage, `lastPresented` is that same deck. For one that was only starting, `interrupted` is that deck at the requested slide and `lastPresented` stays the deck the audience last saw, so the app can offer the one and mention the other; the queue anchor is then the one from before that start, as when the operator cancels it, so Next in queue starts that deck and does not skip it. The app then sends `returnTo(item, slide)` or `goLoop`. A starting deck that was also removed from the queue can no longer be started by id after a restore. A file whose `lastToken` is above 2^53 is corrupt: no show counts that far, and counting on could overflow. Any change to stored types needs a version decision: adding a non-optional field makes old files unreadable.

## State table (this is the test table)

Fixture: loop `L`, situational `S` (armed), queue `A, B, C`; all have safe mode; policy next in queue; guard 3 s.

| Column | State |
|---|---|
| N | nothing started |
| L, S | loop or situational showing |
| T | loop showing, then `goNextInQueue`: starting A |
| TL | A on slide 4, then `goLoop`: starting the loop |
| P, E | A on slide 4 of 10; A on slide 10 with `isAtEnd` |
| G | E, then Next: guard open |
| X | E, then `ended`, then the guard ran out |
| BP, BT | P or T, then black |
| FP, FX | P or X, then freeze |

Reading a cell: `A4` = A on slide 4; `not at end` = `isAtEnd` cleared; `count` = only the slide count is taken from the report; `to A1` = starting A at slide 1; `s` = safe mode; `+black`/`+frozen` = cover; `– reason` = ignored, state unchanged, only a log effect. Every `to …` cell also emits curtain, stop (if something was on), start and a timeout. Player and timer events use the current id unless marked stale. In T and BT nobody has seen A yet, so every operator command that starts something else first returns the queue anchor to what it was before A.

| Event | N | L | S | T | TL |
|---|---|---|---|---|---|
| next | – nothingToShow | – notPresenting | – notPresenting | – transitioning | – transitioning |
| previous | – nothingToShow | – notPresenting | – notPresenting | – transitioning | – transitioning |
| black | – nothingToShow | L1 +black | S1 +black | to A1 +black | to L1 +black |
| goLoop | to L1 | – alreadyThere | to L1 | to L1 | – alreadyThere |
| goSituational | to S1 | to S1 | – alreadyThere | to S1 | to S1 |
| goNextInQueue | to A1 | to A1 | to A1 | – transitioning | to B1 |
| goItem(A) | to A1 | to A1 | to A1 | – alreadyThere | to A1 |
| goItem(C) | to C1 | to C1 | to C1 | to C1 | to C1 |
| returnTo(A,7) | to A7 | to A7 | to A7 | to A7 | to A7 |
| freeze | – nothingToShow | L1 +frozen | S1 +frozen | to A1 +frozen | to L1 +frozen |
| confirmEnd | – noEndGuard | – noEndGuard | – noEndGuard | – noEndGuard | – noEndGuard |
| started(5) | – stale | – stale | – stale | A5 (pre B) | L5 |
| positionChanged(5) | – stale | L5 | S5 | to A1 (count) | to L1 (count) |
| ended | – stale | L1 ended (curtain:last) | S1 ended (curtain:last) | to A1s | to L1s |
| failed | – stale | to L1s | to S1s | to A1s | to L1s |
| stale failed | – stale | – stale | – stale | – stale | – stale |
| transition timeout | – stale | – stale | – stale | to A1s | to L1s |
| guard timeout | – stale | – stale | – stale | – stale | – stale |

| Event | P | E | G | X |
|---|---|---|---|---|
| next | A4 (send next) | A10 guard | to B1 | A10 ended guard |
| previous | A4 (send previous) | A10 not at end (send previous) | A10 not at end (send previous) | to A10 |
| black | A4 +black | A10 +black | A10 +black | A10 ended +black |
| goLoop | to L1 | to L1 | to L1 | to L1 |
| goSituational | to S1 | to S1 | to S1 | to S1 |
| goNextInQueue | to B1 | to B1 | to B1 | to B1 |
| goItem(A) | – alreadyThere | – alreadyThere | – alreadyThere | to A1 |
| goItem(C) | to C1 | to C1 | to C1 | to C1 |
| returnTo(A,7) | A4 (send goTo(slide: 7)) | A10 not at end (send goTo(slide: 7)) | A10 not at end (send goTo(slide: 7)) | to A7 |
| freeze | A4 +frozen | A10 +frozen | A10 +frozen | A10 ended +frozen |
| confirmEnd | – noEndGuard | – noEndGuard | to B1 | – noEndGuard |
| started(5) | – stale | – stale | – stale | – stale |
| positionChanged(5) | A5 | A5 | A5 | – stale |
| ended | A4 ended guard (curtain:last) | A10 ended guard (curtain:last) | A10 ended guard (curtain:last) | – stale |
| failed | to A4s | to A10s | to A10s | – stale |
| stale failed | – stale | – stale | – stale | – stale |
| transition timeout | – stale | – stale | – stale | – stale |
| guard timeout | – stale | – stale | A10 | – stale |

| Event | BP | BT | FP | FX |
|---|---|---|---|---|
| next | A4 | to A1 | – frozen | – frozen |
| previous | A4 | to A1 | – frozen | – frozen |
| black | A4 | to A1 | A4 +black | A10 ended +black |
| goLoop | to L1 | to L1 | to L1 | to L1 |
| goSituational | to S1 | to S1 | to S1 | to S1 |
| goNextInQueue | to B1 | – transitioning | to B1 | to B1 |
| goItem(A) | A4 | to A1 | A4 | to A1 |
| goItem(C) | to C1 | to C1 | to C1 | to C1 |
| returnTo(A,7) | A4 (send goTo(slide: 7)) | to A7 | A4 (send goTo(slide: 7)) | to A7 |
| freeze | – nothingToShow | – nothingToShow | A4 | A10 ended |
| confirmEnd | – noEndGuard | – noEndGuard | – noEndGuard | – noEndGuard |
| started(5) | – stale | A5 +black (pre B) | – stale | – stale |
| positionChanged(5) | A5 +black | to A1 +black (count) | A5 +frozen | – stale |
| ended | A4 ended +black (curtain:last) | to A1s +black | A4 ended +frozen (curtain:last) | – stale |
| failed | to A4s +black | to A1s +black | to A4s +frozen | – stale |
| stale failed | – stale | – stale | – stale | – stale |
| transition timeout | – stale | to A1s +black | – stale | – stale |
| guard timeout | – stale | – stale | – stale | – stale |

Policies, from E with the guard off, on Next. From P on `ended` the results are the same, except that hold and black leave `A4 ended`:

| Policy | More in queue | Last in queue, situational armed | Not armed | No loop either |
|---|---|---|---|---|
| nextInQueue | to B1 | to S1 | to L1 | empty (black), notice `noLoop` |
| fallback | to S1 | to S1 | to L1 | empty, notice |
| hold | stays | stays | stays | stays |
| black | A10 +black | A10 +black | A10 +black | A10 +black |

## Edge cases and failure modes

| Case | Behaviour |
|---|---|
| Rapid Next at the end, guard off | First starts the next item; the rest are ignored while it starts |
| Rapid Next, guard on | The second confirms. Hardware double-fire must be removed by M3's debounce |
| Double click on Next in queue | Second is ignored while a queue item is starting, so no speaker is skipped |
| Empty or finished queue | `goNextInQueue` ignored, notice `queueFinished` |
| Unknown item id | Ignored, notice `unknownItem` |
| `returnTo` an item removed from the queue | Works if it is on stage or was the last deck; the queue anchor does not move |
| `goItem` on the current item | No restart; reveals it if covered. `returnTo(id, 1)` restarts |
| Situational disarmed, or any edit, while showing | Audience sees no change |
| Item fails under black or freeze | Recovers underneath; the cover stays |
| Deck ends under black or freeze | Policy waits; Next after revealing applies it |
| Previous after the deck ended | Deck starts again at its last slide |
| Previous or `returnTo` after a deck ended in safe mode | Starts again in safe mode; `goItem` tries the real player |
| Next right after Previous or `returnTo` on the last slide | Sent to the player; the deck does not end |
| Item on stage or starting is removed, then put back | The queue goes on after it; it is not played or preloaded again |
| Operator cancels a queue item that was never visible | It does not count as presented: Next in queue starts it again |
| Failure after `ended` | Ignored; the curtain already holds the last frame |
| Preload fails | Notice, no retry; the real start still tries, then degrades |
| No loop configured | Empty (black) and a notice |
| Corrupt or newer file | Moved aside as `<name>.unreadable-<seconds>-<UUID>`, so two in one second are both kept; reported to the app, show starts empty |
| Duplicate queue ids, unusable, very short or very long durations | Fixed by `Show.normalized()` on every way in: end guard 0.1 to 60 s, transition timeout 1 to 300 s, values outside become the nearest limit. Zero, negative, NaN and infinite: guard off, timeout 10 s |
| One id used in two of loop, situational and queue | Not handled: ids are unique across the show, and ingest (M7) must ensure it |

## Risks

1. **The player contract is a guess until S2, S3 and S5.** If an engine cannot tell when slide 1 is visible, or closes its show before `ended` arrives, `started` and `.lastFrame` need work in M5 and M6. The core only sees events, so it should not change (reasoned).
2. **The start timeout (10 s) is a guess.** Too short sends a slow but healthy PowerPoint deck to safe mode; too long leaves a still picture on stage. S5 gives the number.
3. **Saved-file compatibility.** The format is Swift's synthesised `Codable`; renaming a case or field breaks old files. A golden-file test in U9 catches it.

## Units of work

Nine stacked pull requests, U1 to U9; only U9 may run beside others (it needs U2). Branches `feat/m1-<n>-<name>`. Conventional commits, no attribution lines (project rule). `src` = `Packages/PresenterCore/Sources/PresenterCore`, `tests` = `Packages/PresenterCore/Tests/PresenterCoreTests`.

Every unit is accepted when:

- `swift test --package-path Packages/PresenterCore` exits 0, no warnings from our files, and all tests named in the unit exist;
- the import guard from P0.0 still passes;
- the coverage command in the test plan shows no uncovered line in the unit's files.

Where a unit adds a case to an existing enum or a line to an existing file, that is listed under "Adds". Nothing else in earlier files changes. I built the U3 and U4 stages separately this way (verified: both compile).

### U1 Models: [sonnet/low]

Depends on P0.0 U1. Owns `src/Item.swift`, `src/Show.swift`, `tests/ShowTests.swift`, `tests/Fixtures.swift` (items L, S, A, B, C and `Show.fixture`). Leaves `PresenterCoreInfo.swift` alone.

Tests: `itemAfterAnchor` rows: nil gives A, A gives B, C gives nil, unknown gives A, empty queue gives nil. `endPolicy` rows: item override, default. `normalized` rows: duplicate id keeps the first; guard 0, -1, infinity become nil; timeout 0, NaN become 10; valid show unchanged. `codableRoundTrip`: full show and empty show are equal after encode and decode; an `ItemID` encodes as a plain string.

`Item.swift`

```swift
import Foundation

public struct ItemID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(UUID.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum ItemKind: String, Codable, Sendable, CaseIterable { case powerpoint, keynote, pdf, video, images, html }

public struct SourceFile: Codable, Equatable, Sendable {
    public var originalPath: String
    public var checksum: String?
    public init(originalPath: String, checksum: String? = nil) { self.originalPath = originalPath; self.checksum = checksum }
}

public struct SafeModeAssets: Codable, Equatable, Sendable {
    public var directory: String // relative to the library root
    public var slideCount: Int
    public init(directory: String, slideCount: Int) { self.directory = directory; self.slideCount = slideCount }
}

public enum PreflightStatus: String, Codable, Sendable { case unchecked, green, amber, red }

public struct PreflightResult: Codable, Equatable, Sendable {
    public var status: PreflightStatus
    public var issues: [String]
    public init(status: PreflightStatus = .unchecked, issues: [String] = []) { self.status = status; self.issues = issues }
}

public enum EndOfDeckPolicy: String, Codable, Sendable, CaseIterable { case nextInQueue, fallback, hold, black }

public struct Item: Codable, Equatable, Identifiable, Sendable {
    public let id: ItemID
    public var title: String
    public var kind: ItemKind
    public var source: SourceFile
    public var libraryPath: String // relative to the library root
    public var safeMode: SafeModeAssets?
    public var preflight: PreflightResult
    public var endPolicy: EndOfDeckPolicy? // nil: use ShowSettings.defaultEndPolicy
    public init(id: ItemID = ItemID(), title: String, kind: ItemKind, source: SourceFile, libraryPath: String,
                safeMode: SafeModeAssets? = nil, preflight: PreflightResult = .init(), endPolicy: EndOfDeckPolicy? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.source = source; self.libraryPath = libraryPath
        self.safeMode = safeMode; self.preflight = preflight; self.endPolicy = endPolicy
    }
}
```

`Show.swift`

```swift
import Foundation

public struct ShowSettings: Codable, Equatable, Sendable {
    public var defaultEndPolicy: EndOfDeckPolicy
    public var endGuardSeconds: Double? // nil: guard off
    public var transitionTimeoutSeconds: Double
    public init(defaultEndPolicy: EndOfDeckPolicy = .nextInQueue, endGuardSeconds: Double? = 3,
                transitionTimeoutSeconds: Double = 10) {
        self.defaultEndPolicy = defaultEndPolicy; self.endGuardSeconds = endGuardSeconds
        self.transitionTimeoutSeconds = transitionTimeoutSeconds
    }
}

public struct Show: Codable, Equatable, Sendable {
    public var loop: Item? // nil only until the operator has chosen one
    public var situational: Item?
    public var isSituationalArmed: Bool
    public var queue: [Item]
    public var settings: ShowSettings
    public init(loop: Item? = nil, situational: Item? = nil, isSituationalArmed: Bool = false,
                queue: [Item] = [], settings: ShowSettings = .init()) {
        self.loop = loop; self.situational = situational; self.isSituationalArmed = isSituationalArmed
        self.queue = queue; self.settings = settings
    }

    /// The first queue item after `anchor`; the first item when `anchor` is nil or not in the queue.
    public func item(after anchor: ItemID?) -> Item? {
        guard let anchor, let index = queue.firstIndex(where: { $0.id == anchor }) else { return queue.first }
        return index + 1 < queue.count ? queue[index + 1] : nil
    }

    public func endPolicy(for item: Item) -> EndOfDeckPolicy { item.endPolicy ?? settings.defaultEndPolicy }

    /// Drops repeated queue ids (first wins) and replaces unusable durations.
    public func normalized() -> Show {
        var copy = self
        var seen = Set<ItemID>()
        copy.queue = queue.filter { seen.insert($0.id).inserted }
        if let seconds = settings.endGuardSeconds, !(seconds.isFinite && seconds > 0) { copy.settings.endGuardSeconds = nil }
        let timeout = settings.transitionTimeoutSeconds
        if !(timeout.isFinite && timeout > 0) { copy.settings.transitionTimeoutSeconds = ShowSettings().transitionTimeoutSeconds }
        return copy
    }
}
```

### U2 State, events, effects: [sonnet/low]

Depends on U1. Owns `src/ShowState.swift`, `src/ShowEvent.swift`, `src/ShowEffect.swift`, `tests/ShowStateTests.swift`. Types only.

Leave out for now, each added by the unit that handles it: `ShowEvent.input` and `OperatorCommand.freeze` (U4), `OperatorCommand.confirmEnd` (U5), `ShowEvent.showEdited` (U6), `ShowEvent.preloadFailed` (U7). `LogEntry` and the rest are complete.

Tests: `phase` rows: 3 covers × (empty, transitioning, loop, situational, item) = 15 rows; empty is always `black`. `playback` for the three contents. `init` normalises the show.

`ShowState.swift`

```swift
/// Identifies one start of one player. Never reused within a show.
public struct PlaybackID: Hashable, Codable, Sendable {
    public let rawValue: UInt64
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
}

public enum ContentSource: String, Codable, Sendable { case loop, situational, item }
public enum PlaybackMode: String, Codable, Sendable { case primary, safeMode }

public struct Position: Codable, Equatable, Sendable {
    public var slide: Int // 1-based, in file order
    public var count: Int?
    public var isAtEnd: Bool // the player decides: the next `next` would end the deck
    public init(slide: Int, count: Int? = nil, isAtEnd: Bool = false) { self.slide = slide; self.count = count; self.isAtEnd = isAtEnd }
}

public struct Playback: Codable, Equatable, Sendable {
    public let id: PlaybackID
    public let source: ContentSource
    public var item: Item // a copy, so an item removed from the show can still play and recover
    public let mode: PlaybackMode
    public var position: Position
    public var hasEnded = false
    public var endGuard: UInt64? // token of the open end-guard window
}

public struct Transition: Codable, Equatable, Sendable {
    public let from: ShowPhase
    public var to: Playback
}

public enum Content: Codable, Equatable, Sendable {
    case empty // nothing to play: output is black
    case transitioning(Transition)
    case showing(Playback)
}

public enum Cover: String, Codable, Sendable { case none, black, frozen }
public enum ShowPhase: String, Codable, Sendable { case loop, situational, presenting, transitioning, black, frozen }

public struct ResumePoint: Codable, Equatable, Sendable {
    public var item: Item
    public var slide: Int
}

public struct PreloadSlot: Codable, Equatable, Sendable {
    public var itemID: ItemID
    public var libraryPath: String
}

public struct ShowState: Codable, Equatable, Sendable {
    public internal(set) var show: Show
    public internal(set) var content: Content = .empty
    public internal(set) var cover: Cover = .none
    public internal(set) var queueAnchor: ItemID? // last queue item started; nil: before the first
    public internal(set) var lastPresented: ResumePoint?
    public internal(set) var preload: PreloadSlot?
    var lastToken: UInt64 = 0

    public init(show: Show) { self.show = show.normalized() }

    public var playback: Playback? {
        switch content {
        case .empty: nil
        case .transitioning(let transition): transition.to
        case .showing(let playback): playback
        }
    }

    /// What the audience's output is covered with.
    public var outputCover: Cover { content == .empty ? .black : cover }

    public var phase: ShowPhase {
        switch (outputCover, content) {
        case (.black, _), (.none, .empty): .black
        case (.frozen, _): .frozen
        case (.none, .transitioning): .transitioning
        case (.none, .showing(let playback)):
            switch playback.source {
            case .loop: .loop
            case .situational: .situational
            case .item: .presenting
            }
        }
    }
}
```

`ShowEvent.swift`

```swift
public enum InputAction: String, Codable, Sendable, CaseIterable { case next, previous, black }

public enum OperatorCommand: Equatable, Sendable {
    case goLoop, goSituational, goNextInQueue
    case goItem(ItemID)
    case returnTo(ItemID, slide: Int)
    case freeze
    case confirmEnd
}

public enum PlayerEvent: Equatable, Sendable {
    case started(Position) // the requested slide is visible behind the curtain
    case positionChanged(Position)
    case ended
    case failed(reason: String)
}

public enum TimerID: Hashable, Sendable {
    case transition(PlaybackID)
    case endGuard(UInt64)
}

public enum ShowEvent: Equatable, Sendable {
    case input(InputAction)
    case command(OperatorCommand)
    case player(PlaybackID, PlayerEvent)
    case timerFired(TimerID)
    case showEdited(Show)
    case preloadFailed(ItemID, reason: String)
}
```

`ShowEffect.swift`

```swift
public struct PlaybackRequest: Equatable, Sendable {
    public let id: PlaybackID
    public let item: Item
    public let mode: PlaybackMode
    public let slide: Int
    public let loops: Bool
}

public enum PlayerCommand: Equatable, Sendable { case next, previous, goTo(slide: Int) }

public enum CurtainImage: Equatable, Sendable {
    case asSeen // a still of what the audience sees now, covers included
    case lastFrame(PlaybackID)
}

public enum OperatorNotice: Equatable, Sendable {
    case playbackFailed(ItemID, PlaybackMode, reason: String)
    case preloadFailed(ItemID, reason: String)
    case unknownItem(ItemID)
    case noLoop, noSituational, queueFinished
}

public enum IgnoreReason: String, Equatable, Sendable {
    case alreadyThere, frozen, heldAtEnd, noEndGuard, nothingToShow, notPresenting, stale, transitioning, unavailable
}

public enum Outcome: Equatable, Sendable { case handled, ignored(IgnoreReason) }

public struct LogEntry: Equatable, Sendable {
    public let event: ShowEvent
    public let from: ShowPhase
    public let to: ShowPhase
    public let outcome: Outcome
}

public enum ShowEffect: Equatable, Sendable {
    case setCover(Cover)
    case showCurtain(CurtainImage)
    case hideCurtain
    case start(PlaybackRequest)
    case send(PlaybackID, PlayerCommand)
    case stop(PlaybackID)
    case preload(Item)
    case cancelPreload(ItemID)
    case startTimer(TimerID, seconds: Double)
    case cancelTimer(TimerID)
    case notify(OperatorNotice)
    case persist // the state returned with this effect
    case log(LogEntry)
}
```

### U3 Transitions, go commands, failure ladder: [sonnet/high]

Depends on U2. Owns `src/ShowReducer.swift`, `src/ShowDraft+Transitions.swift`, `src/ShowDraft+Commands.swift`, `src/ShowDraft+Player.swift`, `tests/StateFixtures.swift` (builders for the table's columns), `tests/TransitionTests.swift`, `tests/FailureLadderTests.swift`.

Leave out: the `.input`, `.showEdited`, `.preloadFailed` arms and `updatePreload()` in `reduce`; the `.freeze` and `.confirmEnd` arms; the `playerEnded(playback)` line.

Tests:
- `goCommands`: rows goLoop to returnTo for columns N, L, S, T, TL, P, E. Check content, `phase` and the exact effect list, ids included.
- `playerEvents`: rows started to transition timeout for the same columns. `ended` in P and E only marks the deck ended for now.
- `ladder`: from A at slide 4, repeated failure gives A safe at 4, S, S safe, L, L safe, empty. Rows: by `failed`, by timeout, without safe assets, disarmed, no situational, no loop.
- `safeModeClampsSlide`: slide 12 with 10 images starts at 10.
- `anchor`: go sets it; loop and situational leave it; a failed start keeps it.
- `resolve`: loop id and situational id go to those sources; removed item found on stage; removed item found in `lastPresented`; unknown.
- `returnToWhileStarting`: same slide ignored; other slide restarts in the same mode.
- `coverOrder`: from N, `setCover(.none)` comes after `start`. When the last ladder step fails, `setCover(.black)` is first.
- `guardClearedOnLeave`: a hand-built playback with `endGuard` set, then goLoop, cancels that timer. `guardTimer`: current token clears it, old token is stale.
- `everyStepLogsOnce`; `persistOnlyWhenChanged`.

`ShowReducer.swift`

```swift
public struct ShowStep: Equatable, Sendable {
    public let state: ShowState
    public let effects: [ShowEffect]
    public let outcome: Outcome
}

public enum ShowReducer {
    public static func reduce(_ old: ShowState, _ event: ShowEvent) -> ShowStep {
        var draft = ShowDraft(state: old)
        switch event {
        case .input(let action): draft.handle(action)
        case .command(let command): draft.handle(command)
        case .player(let id, let playerEvent): draft.handle(playerEvent, from: id)
        case .timerFired(let timer): draft.handleTimer(timer)
        case .showEdited(let show): draft.replaceShow(with: show)
        case .preloadFailed(let id, let reason): draft.preloadFailed(id, reason: reason)
        }
        draft.updatePreload()
        return draft.finish(from: old, event: event)
    }
}

/// The working copy one event is applied to.
struct ShowDraft {
    var state: ShowState
    var effects: [ShowEffect] = []
    var outcome: Outcome = .handled

    mutating func ignore(_ reason: IgnoreReason) { outcome = .ignored(reason) }

    func finish(from old: ShowState, event: ShowEvent) -> ShowStep {
        var all = effects
        let cover = state.outputCover
        if cover != old.outputCover {
            // Cover first when hiding, last when revealing, so nothing in between is ever seen.
            all.insert(.setCover(cover), at: cover == .none ? all.endIndex : 0)
        }
        if state != old { all.append(.persist) }
        all.append(.log(LogEntry(event: event, from: old.phase, to: state.phase, outcome: outcome)))
        return ShowStep(state: state, effects: all, outcome: outcome)
    }
}
```

`ShowDraft+Transitions.swift`

```swift
extension ShowDraft {
    mutating func nextToken() -> UInt64 {
        state.lastToken += 1
        return state.lastToken
    }

    /// The only way new content is started. Always arms a timeout, so a transition cannot stick.
    mutating func begin(_ source: ContentSource, _ item: Item, slide: Int = 1, mode: PlaybackMode = .primary) {
        let from = state.phase
        effects.append(.showCurtain(.asSeen))
        releaseContent()
        var start = max(1, slide)
        if mode == .safeMode, let count = item.safeMode?.slideCount { start = max(1, min(start, count)) }
        let id = PlaybackID(nextToken())
        let playback = Playback(id: id, source: source, item: item, mode: mode, position: Position(slide: start))
        state.content = .transitioning(Transition(from: from, to: playback))
        if source == .item, state.show.queue.contains(where: { $0.id == item.id }) { state.queueAnchor = item.id }
        if state.preload?.itemID == item.id { state.preload = nil }
        effects.append(.start(PlaybackRequest(id: id, item: item, mode: mode, slide: start, loops: source != .item)))
        effects.append(.startTimer(.transition(id), seconds: state.show.settings.transitionTimeoutSeconds))
    }

    mutating func releaseContent() {
        switch state.content {
        case .empty: return
        case .transitioning(let transition):
            effects.append(.cancelTimer(.transition(transition.to.id)))
            effects.append(.stop(transition.to.id))
        case .showing(let playback):
            disarmEndGuard()
            if playback.source == .item {
                state.lastPresented = ResumePoint(item: playback.item, slide: playback.position.slide)
            }
            effects.append(.stop(playback.id))
        }
        state.content = .empty
    }

    mutating func goFallback() {
        if state.show.isSituationalArmed, let situational = state.show.situational {
            begin(.situational, situational)
        } else {
            goLoopOrEmpty()
        }
    }

    mutating func goLoopOrEmpty() {
        if let loop = state.show.loop {
            begin(.loop, loop)
        } else {
            releaseContent()
            effects.append(.notify(.noLoop))
        }
    }

    /// Each failure moves strictly down: primary, safe mode, situational, loop, empty (black).
    mutating func recover(_ failed: Playback, reason: String) {
        effects.append(.notify(.playbackFailed(failed.item.id, failed.mode, reason: reason)))
        if failed.mode == .primary, failed.item.safeMode != nil {
            begin(failed.source, failed.item, slide: failed.position.slide, mode: .safeMode)
            return
        }
        switch failed.source {
        case .item: goFallback()
        case .situational: goLoopOrEmpty()
        case .loop: releaseContent()
        }
    }

    mutating func handleTimer(_ timer: TimerID) {
        switch timer {
        case .transition(let id):
            guard case .transitioning(let transition) = state.content, transition.to.id == id else { return ignore(.stale) }
            recover(transition.to, reason: "timed out")
        case .endGuard(let token):
            guard case .showing(var playback) = state.content, playback.endGuard == token else { return ignore(.stale) }
            playback.endGuard = nil
            state.content = .showing(playback)
        }
    }

    mutating func disarmEndGuard() {
        guard case .showing(var playback) = state.content, let token = playback.endGuard else { return }
        playback.endGuard = nil
        state.content = .showing(playback)
        effects.append(.cancelTimer(.endGuard(token)))
    }
}
```

`ShowDraft+Commands.swift`

```swift
extension ShowDraft {
    mutating func handle(_ command: OperatorCommand) {
        switch command {
        case .goLoop:
            guard let loop = state.show.loop else { return refuse(.noLoop) }
            go(.loop, loop)
        case .goSituational:
            guard let situational = state.show.situational else { return refuse(.noSituational) }
            go(.situational, situational)
        case .goNextInQueue:
            // A double click must not skip a speaker.
            if case .transitioning(let transition) = state.content, transition.to.source == .item { return ignore(.transitioning) }
            guard let next = state.show.item(after: state.queueAnchor) else { return refuse(.queueFinished) }
            go(.item, next)
        case .goItem(let id):
            guard let (source, item) = resolve(id) else { return refuse(.unknownItem(id)) }
            go(source, item)
        case .returnTo(let id, let slide):
            guard let (source, item) = resolve(id) else { return refuse(.unknownItem(id)) }
            go(source, item, slide: max(1, slide))
        case .freeze: toggleFreeze()
        case .confirmEnd: confirmEnd()
        }
    }

    private mutating func refuse(_ notice: OperatorNotice) {
        effects.append(.notify(notice))
        ignore(.unavailable)
    }

    private func resolve(_ id: ItemID) -> (ContentSource, Item)? {
        if let item = state.show.queue.first(where: { $0.id == id }) { return (.item, item) }
        if let loop = state.show.loop, loop.id == id { return (.loop, loop) }
        if let situational = state.show.situational, situational.id == id { return (.situational, situational) }
        if let playback = state.playback, playback.item.id == id { return (playback.source, playback.item) }
        if let resume = state.lastPresented, resume.item.id == id { return (.item, resume.item) }
        return nil
    }

    /// `slide == nil` means "be on this item": it never restarts an item that is already on.
    private mutating func go(_ source: ContentSource, _ item: Item, slide: Int? = nil) {
        let wasCovered = state.cover != .none
        defer { state.cover = .none }
        guard let current = state.playback, current.source == source, current.item.id == item.id, !current.hasEnded else {
            return begin(source, item, slide: slide ?? 1)
        }
        if let slide {
            switch state.content {
            case .showing:
                disarmEndGuard()
                effects.append(.send(current.id, .goTo(slide: slide)))
                return
            case .transitioning where current.position.slide != slide:
                return begin(source, item, slide: slide, mode: current.mode)
            default: break
            }
        }
        if !wasCovered { ignore(.alreadyThere) }
    }
}
```

`ShowDraft+Player.swift`

```swift
extension ShowDraft {
    mutating func handle(_ event: PlayerEvent, from id: PlaybackID) {
        guard var playback = state.playback, playback.id == id else { return ignore(.stale) }
        switch (state.content, event) {
        case (.transitioning, .started(let position)):
            playback.position = position
            state.content = .showing(playback)
            effects += [.cancelTimer(.transition(id)), .hideCurtain]
        case (.transitioning(var transition), .positionChanged(let position)):
            transition.to.position = position
            state.content = .transitioning(transition)
        case (.transitioning, .ended): recover(playback, reason: "ended before it was shown")
        case (_, .failed(let reason)):
            if playback.hasEnded { return ignore(.stale) } // its last frame is already held by the curtain
            recover(playback, reason: reason)
        case (_, .positionChanged(let position)):
            if playback.hasEnded { return ignore(.stale) }
            if !position.isAtEnd { disarmEndGuard(); playback.endGuard = nil }
            playback.position = position
            state.content = .showing(playback)
        case (_, .ended):
            if playback.hasEnded { return ignore(.stale) }
            playback.hasEnded = true
            state.content = .showing(playback)
            effects.append(.showCurtain(.lastFrame(id)))
            playerEnded(playback)
        case (_, .started): ignore(.stale)
        }
    }
}
```

### U4 Clicker inputs, black, freeze: [sonnet/medium]

Depends on U3. Owns `src/ShowDraft+Inputs.swift`, `tests/InputTests.swift`. Adds `ShowEvent.input`, `OperatorCommand.freeze` and their arms.

For this unit only, the `next` branch at the end calls `ignore(.heldAtEnd)` instead of `reachEnd(playback, byPress: true)`.

Tests: rows next, previous, black, freeze for all columns except G (X built with the guard off; Next in E and X is `– heldAtEnd` until U5). All remaining rows for BP, BT, FP, FX, with `ended` under a cover changing nothing visible. `coverFirstWhenHiding`, `coverLastWhenRevealing`.

`ShowDraft+Inputs.swift`

```swift
extension ShowDraft {
    mutating func handle(_ action: InputAction) {
        if action == .black { return toggleBlack() }
        if state.content == .empty { return ignore(.nothingToShow) }
        switch state.cover {
        case .frozen: return ignore(.frozen)
        case .black: state.cover = .none // reveal only: the speaker sees where they are before moving
            return
        case .none: break
        }
        guard case .showing(let playback) = state.content else { return ignore(.transitioning) }
        guard playback.source == .item else { return ignore(.notPresenting) }
        if action == .next {
            if playback.hasEnded || playback.position.isAtEnd { reachEnd(playback, byPress: true) } else {
                effects.append(.send(playback.id, .next))
            }
        } else if playback.hasEnded {
            begin(.item, playback.item, slide: playback.position.slide, mode: playback.mode)
        } else {
            disarmEndGuard()
            effects.append(.send(playback.id, .previous))
        }
    }

    private mutating func toggleBlack() {
        if state.content == .empty { return ignore(.nothingToShow) }
        disarmEndGuard()
        state.cover = state.cover == .black ? .none : .black
    }

    mutating func toggleFreeze() {
        if state.outputCover == .black { return ignore(.nothingToShow) }
        disarmEndGuard()
        state.cover = state.cover == .frozen ? .none : .frozen
    }
}
```

### U5 End-of-deck policies and end guard: [sonnet/high]

Depends on U4. Owns `src/ShowDraft+EndOfDeck.swift`, `tests/EndOfDeckTests.swift`. Adds `OperatorCommand.confirmEnd` and its arm, the `playerEnded(playback)` line in `ShowDraft+Player.swift`, the `reachEnd` call in `ShowDraft+Inputs.swift`; updates the U3 and U4 rows this changes (E and X on Next, P and E on `ended`).

Tests:
- `policies`: the 16 cells of the policy table, once by Next at the end and once by `ended`.
- `guard`: first Next opens it; second Next, `confirmEnd` leave; timer closes it; Next after that opens it with a new token; the old token's timer is stale.
- `guardCancelled` by Previous, black, freeze, returnTo, a position that is not at the end; each cancels the timer.
- `endedNeverConfirmsGuard`: G on `ended` stays, held.
- `video`: `ended` applies the policy at once with the guard on, also with the guard open; Next in a video at the end opens the guard.
- `endedUnderCover`: black or freeze, `ended`, reveal: held; Next then applies the policy.
- `policyEditedToHold` while the guard is open: `confirmEnd` stays on the deck (build the state by hand; `showEdited` comes in U6).
- `blackPolicy`: Next after it reveals the last slide; the following Next goes black again.
- Column G and the confirmEnd row of the state table.

`ShowDraft+EndOfDeck.swift`

```swift
extension ShowDraft {
    /// `playback` is the current content. `byPress` is false for a video that ran out: the end guard is about accidental presses.
    mutating func reachEnd(_ playback: Playback, byPress: Bool) {
        let policy = state.show.endPolicy(for: playback.item)
        if policy == .hold { return ignore(.heldAtEnd) }
        if byPress, playback.endGuard == nil, let seconds = state.show.settings.endGuardSeconds {
            var guarded = playback
            let token = nextToken()
            guarded.endGuard = token
            state.content = .showing(guarded)
            effects.append(.startTimer(.endGuard(token), seconds: seconds))
            return
        }
        leaveDeck(policy)
    }

    /// The player ended the deck itself, or as the result of a Next we could not recognise as the last one.
    mutating func playerEnded(_ playback: Playback) {
        guard playback.source == .item, state.cover == .none,
              state.show.endPolicy(for: playback.item) != .hold else { return }
        let isVideo = playback.item.kind == .video
        if playback.endGuard != nil, !isVideo { return } // only a press or the operator confirms the guard
        reachEnd(playback, byPress: !isVideo)
    }

    mutating func confirmEnd() {
        guard case .showing(let playback) = state.content, playback.endGuard != nil else { return ignore(.noEndGuard) }
        leaveDeck(state.show.endPolicy(for: playback.item))
    }

    private mutating func leaveDeck(_ policy: EndOfDeckPolicy) {
        disarmEndGuard()
        switch policy {
        case .nextInQueue:
            if let next = state.show.item(after: state.queueAnchor) { begin(.item, next) } else { goFallback() }
        case .fallback: goFallback()
        case .hold: break
        case .black: state.cover = .black
        }
    }
}
```

### U6 Editing a running show: [sonnet/medium]

Depends on U5. Owns `src/ShowDraft+Edits.swift`, `tests/ShowEditTests.swift`. Adds `ShowEvent.showEdited` and its arm.

Tests, each also checking that no effect except persist and log is emitted: add, reorder and remove other items; remove the current item (keeps playing, next is the right one); remove the anchor and everything before it (anchor nil); change title and policy of the item on stage and of one starting (picked up); disarm or remove situational while it shows; replace the loop while it shows, then `goLoop` starts the new one; edit in state N; same show again changes nothing.

`ShowDraft+Edits.swift`

```swift
extension ShowDraft {
    /// Editing never changes what the audience sees.
    mutating func replaceShow(with newShow: Show) {
        let old = state.show
        let new = newShow.normalized()
        state.show = new
        let kept = Set(new.queue.map(\.id))
        if let anchor = state.queueAnchor, !kept.contains(anchor) {
            // The anchor was removed: step back to the nearest earlier item that is still queued.
            let before = old.queue.prefix { $0.id != anchor }
            state.queueAnchor = before.last { kept.contains($0.id) }?.id
        }
        let items = new.queue + [new.loop, new.situational].compactMap { $0 }
        switch state.content {
        case .empty: break
        case .showing(let playback):
            state.content = .showing(playback.refreshed(from: items))
        case .transitioning(let transition):
            state.content = .transitioning(Transition(from: transition.from, to: transition.to.refreshed(from: items)))
        }
    }
}

private extension Playback {
    /// Picks up edits such as a new policy or new safe-mode assets. A removed item keeps its copy.
    func refreshed(from items: [Item]) -> Playback {
        var copy = self
        copy.item = items.first { $0.id == item.id } ?? item
        return copy
    }
}
```

### U7 Preload policy: [sonnet/medium]

Depends on U6. Owns `src/ShowDraft+Preload.swift`, `tests/PreloadTests.swift`. Adds `ShowEvent.preloadFailed`, its arm, and `draft.updatePreload()` before `finish`. Exact effect lists in U3 to U5 gain preload effects: strip them in the shared test helper rather than editing each row.

Tests: `candidate` rows: N nil; starting nil; loop showing gives A; loop showing with the queue finished nil; A gives B; C gives S if armed, else L; no loop nil. `slot`: started emits one preload; position changes emit none; starting the preloaded item takes the slot without cancel; going elsewhere keeps it until the new content is up, then swaps if needed; reorder and changed `libraryPath` cancel and preload; disarming swaps S for L. `failure`: notice once, no retry on later events; other item is stale.

`ShowDraft+Preload.swift`

```swift
extension ShowState {
    /// The item most likely to be needed next: the next queued item, else (while a deck is on) the fallback.
    var preloadCandidate: Item? {
        guard case .showing(let playback) = content else { return nil }
        if let next = show.item(after: queueAnchor) { return next }
        guard playback.source == .item else { return nil }
        if show.isSituationalArmed, let situational = show.situational { return situational }
        return show.loop
    }
}

extension ShowDraft {
    mutating func updatePreload() {
        guard case .showing = state.content else { return } // never compete with a start in progress
        let wanted = state.preloadCandidate
        let slot = wanted.map { PreloadSlot(itemID: $0.id, libraryPath: $0.libraryPath) }
        guard slot != state.preload else { return }
        if let old = state.preload { effects.append(.cancelPreload(old.itemID)) }
        if let wanted { effects.append(.preload(wanted)) }
        state.preload = slot
    }

    /// The slot stays, so a failing preload is not retried in a loop. The real start still tries, then degrades.
    mutating func preloadFailed(_ id: ItemID, reason: String) {
        guard state.preload?.itemID == id else { return ignore(.stale) }
        effects.append(.notify(.preloadFailed(id, reason: reason)))
    }
}
```

### U8 `ShowController` and invariant test: [sonnet/medium]

Depends on U7. Owns `src/ShowController.swift`, `tests/ShowControllerTests.swift`, `tests/InvariantTests.swift`.

Note: the controller holds its handler strongly. A handler that keeps the controller must do so `weak` or live as long as the app.

Tests:
- `effectsInOrder` with a recording handler; the state passed is the new one.
- `reentrantSend`: a handler that answers every `start` with `failed` ends in `black` after exactly 6 starts from `goItem(A)` and does not recurse.
- `invariants`: random walks with a **seeded** generator (write a 10-line SplitMix64; print the seed on failure), all 4 policies × guard on and off, 150 walks × 80 events drawn from the table's rows. After each event: started and not stopped players = the current one; running timers = exactly those the state needs; the preload matches the slot; ignored means unchanged state; an open guard means no cover; firing the timeout repeatedly leaves `transitioning` within 6 steps. The same walks, unseeded, passed on the prototype (verified).

`ShowController.swift`

```swift
public protocol ShowEffectHandler: AnyObject {
    /// Must return at once and never block. May call `ShowController.send` synchronously.
    func handle(_ effect: ShowEffect, state: ShowState)
}

/// Owns the state. Not thread-safe by design: the app keeps it on one actor.
public final class ShowController {
    public private(set) var state: ShowState
    private let handler: any ShowEffectHandler
    private var pending: [ShowEvent] = []
    private var isDraining = false

    public init(state: ShowState, handler: any ShowEffectHandler) {
        self.state = state
        self.handler = handler
    }

    /// Events sent while effects are running are applied afterwards, in order.
    public func send(_ event: ShowEvent) {
        pending.append(event)
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }
        while !pending.isEmpty {
            let step = ShowReducer.reduce(state, pending.removeFirst())
            state = step.state
            for effect in step.effects { handler.handle(effect, state: step.state) }
        }
    }
}
```

### U9 Persistence and restore: [sonnet/medium]

Depends on U2 for code; its tests use U3's builders, so stack it after U3 or later. Owns `src/ShowSnapshot.swift`, `src/ShowStateStore.swift`, `tests/PersistenceTests.swift`, with the golden JSON as a string literal in the test.

Tests: `restore` for every column: phase black, no preload, token carried on; `interrupted` is set only for A columns, with the right slide (T gives 1, P gives 4). `returnTo` after restore starts A at 4; `goNextInQueue` starts B. `errors`: empty data, `{`, `[]`, version 0, version 1 with a broken state are corrupt; version 2 is `newerVersion(2)` even with unknown content. `golden`: a literal version 1 file still decodes to the expected state. `store`: nothing saved; save and load; a second save replaces; unreadable file is moved aside and the next load says nothing saved; a directory at the path is corrupt; an unwritable folder reports `movedTo: nil`; save to a missing folder throws.

`ShowSnapshot.swift`

```swift
import Foundation

public enum ShowSnapshotError: Error, Equatable {
    case corrupt
    case newerVersion(Int)
}

public struct RestoredShow: Equatable, Sendable {
    public let state: ShowState // nothing on stage yet: the app sends `returnTo` or `goLoop`
    public let interrupted: ResumePoint? // set when a deck was on stage at the last save
}

public enum ShowSnapshot {
    public static let currentVersion = 1

    private struct Header: Codable { let version: Int }
    private struct File: Codable { let version: Int; let savedAt: Double; let state: ShowState }

    public static func encode(_ state: ShowState, savedAt: Date) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(File(version: currentVersion, savedAt: savedAt.timeIntervalSince1970, state: state))
    }

    public static func decode(_ data: Data) throws(ShowSnapshotError) -> RestoredShow {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.version >= 1 else { throw .corrupt }
        guard header.version <= currentVersion else { throw .newerVersion(header.version) }
        guard let file = try? decoder.decode(File.self, from: data) else { throw .corrupt }
        return restore(file.state)
    }

    private static func restore(_ saved: ShowState) -> RestoredShow {
        var state = ShowState(show: saved.show)
        state.queueAnchor = saved.queueAnchor
        state.lastPresented = saved.lastPresented
        state.lastToken = saved.lastToken
        var interrupted: ResumePoint?
        if let playback = saved.playback, playback.source == .item {
            interrupted = ResumePoint(item: playback.item, slide: playback.position.slide)
            state.lastPresented = interrupted
        }
        return RestoredShow(state: state, interrupted: interrupted)
    }
}
```

`ShowStateStore.swift`

```swift
import Foundation

public enum ShowLoadResult: Equatable, Sendable {
    case nothingSaved
    case restored(RestoredShow)
    case unreadable(ShowSnapshotError, movedTo: URL?)
}

/// One JSON file, replaced atomically. Calls do disk I/O: the app runs them off the main thread.
public struct ShowStateStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }

    public func save(_ state: ShowState, at date: Date) throws {
        try ShowSnapshot.encode(state, savedAt: date).write(to: fileURL, options: .atomic)
    }

    /// Never throws: an unreadable file is moved aside, so the next save cannot destroy it.
    public func load(now: Date) -> ShowLoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .nothingSaved }
        do throws(ShowSnapshotError) {
            guard let data = try? Data(contentsOf: fileURL) else { throw .corrupt }
            return .restored(try ShowSnapshot.decode(data))
        } catch {
            let aside = fileURL.appendingPathExtension("unreadable-\(Int(now.timeIntervalSince1970))")
            let moved = (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil
            return .unreadable(error, movedTo: moved ? aside : nil)
        }
    }
}
```

## Test plan

Swift Testing with `@Test(arguments:)`, one row per table cell, the row's name in its argument. No sleeps and no real clock.

Coverage:

```sh
cd Packages/PresenterCore && swift test --enable-code-coverage
BIN=$(swift build --show-bin-path)
xcrun llvm-cov report "$BIN"/*.xctest/Contents/MacOS/* -instr-profile "$BIN/codecov/default.profdata" -ignore-filename-regex='Tests|\.build'
```

Expected after U9: 100% of lines in every file under `Sources`. My rough tests reached 99.8%, and I saw no line that cannot be reached. Line coverage is not path coverage: the state table and the invariant walk carry that claim.

## Questions

None blocks a start: each recommended answer is what the code does, and the alternative is small. "Before" names the unit that would change.

| # | Question | Recommended (built) | If not | Before |
|---|---|---|---|---|
| 1 | Next on the clicker while loop or situational is on? | Ignored; the operator starts the next speaker, so a leaving speaker cannot start someone else's deck | Start next in queue: one line in U4 | U4 |
| 2 | Next or Previous while black? | Reveals the current slide without moving | Ignore, or reveal and move: one line | U4 |
| 3 | What does freeze do to the clicker? | Audience keeps the still picture; Next and Previous are ignored; any go command ends the freeze | Let the deck move underneath: remove one line | U4 |
| 4 | Default policy and end guard? | Next in queue, guard on, 3 s | Change defaults in `ShowSettings` | U1 |
| 5 | Does the guard apply to a video that runs out? | No, the policy applies at once | Yes: one line | U5 |
| 6 | A deck will not start, even in safe mode? | Situational if armed, else loop, plus a notice; never the next speaker | Next in queue: one line in `recover` | U3 |
| 7 | Situational button when it is disarmed? | Works; "armed" only controls the automatic fallback | Refuse: one guard | U3 |
| 8 | Clicking the item already on stage? | Nothing (reveals if covered) | Restart at slide 1 | U3 |
| 9 | After going back to an earlier speaker, what is next? | The item after that one, so a later speaker can come up again | Remember played items: a new field, so decide before U9 | U3 |
| 10 | After a crash of The Presenter: resume the deck by itself, or ask? | Decide in M9; the core supports both. I would resume by itself after a crash and ask after a normal quit | | M9 |
| 11 | Sound under black and freeze? | Decide in M4; I would mute under black | | M4 |

## Not verified

- Behaviour of real players, PowerPoint and Keynote; every contract point above is an assumption until M4 to M6.
- That 10 s and 3 s suit a real stage.
- Running on macOS 14 or 15: only built with that deployment target.
- Building on Windows.
- `Data.write(.atomic)` surviving a power cut.
- Stages U5 to U8 were compiled only together, not one by one.
- Test framework: assumed Swift Testing, as in P0.0's spec; it runs with this toolchain (verified).
