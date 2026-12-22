# M4 spec: `Player` protocol and own players

Planner, 2026-12-22. Labels: **verified** = I ran a probe or read the SDK header; **reasoned** = inferred; **not verified** = open. Probes were temporary packages outside the repository, run with `swift test` on this Mac (Apple Silicon, macOS 26, Swift 6.4, tools 6.0, target macOS 14), with no window and no permission prompt.

## Goal and non-goals

Goal: `ShowController`'s effects drive real players for PDF, images, video and safe mode, tested headless, with a view that M2 can host unchanged.

Non-goals: output window and curtain (M2), Keynote and PowerPoint (M5, M6), writing safe-mode assets and preflight (M7), presenter view (M8), saving to disk and watchdog (M9). **HTML is left out**: the work plan puts it in Phase 2 with its reveal.js adapter, it needs its own end-of-deck rule, and nothing in M5 to M9 needs it. The hosting contract is an `NSView`, so `WKWebView` fits later. Until then an HTML item fails with "format not supported" and the core falls back.

## Current behaviour

- `ShowReducer` emits effects; `ShowController` hands them to a `ShowEffectHandler`. No handler exists; M1's spec leaves it to M4. The contract is M1's `spec.md` → Contracts, points 1 to 12.
- **`Packages/PresenterPlayers` is not on this branch.** It is on `chore/p0.0-packages` and `fix/p0.0-review`, which are not ancestors of `feat/m4-players` (verified with git). A trial merge of either reports no conflict (verified with `git merge-tree`). See U0.
- The core forgets its preload slot without `cancelPreload` when that item starts, also when it starts in safe mode (`ShowDraft+Transitions.swift`, `begin`). The handler must drop the unused player itself or it leaks.

## Design

| Decision | Reason | Rejected |
|---|---|---|
| `Player`, `PlayerError` and `PlayerCoordinator` (the effect handler) live in `PresenterCore`, importing nothing | Portable; engines and tests need no AppKit; the coordinator is pure logic | In `PresenterPlayers`: ties the show loop to AppKit |
| `StagePlayer: Player` in `PresenterPlayers` adds the view, stills and thumbnails | `CGImage` and `NSView` may not enter the core. Engines conform to `Player` only; their thumbnails come from safe-mode images (M7) | Thumbnails as PNG `Data` in the core |
| Everything on `Player` is `@MainActor`; rendering runs on a serial-queue actor per document | `ShowController` stays on one actor and presses keep their order. PDF rendering off the main thread works (verified; Apple does not document it) | A `Player` actor: a second Next could overtake |
| Events go through a synchronous main-actor closure, not an `AsyncStream` | Emission order is delivery order, and the core knows the new position before the next press. `ShowController.send` accepts calls from inside an effect | Stream: an extra hop per event |
| One `PagedPlayer` with a `PageSource` per format | PDF, images and safe mode share navigation, cache and deadlines | Three copies |
| Players do not know their `PlaybackID`; the coordinator binds it and drops events from any other player | One place for staleness, on top of the core's own check | Tokens in every player |
| Video time is polled through `mediaTime`, never sent as an event | Each `positionChanged` that changes state causes a save | Ticks as events |
| Loop video uses `AVPlayerLooper` | Measured gapless here, see API facts. Fallback: a long `AVMutableComposition`, also measured gapless | Seek to zero at the end |

## Contracts

### Player semantics

States: `idle → loading → ready → playing → stopped`. `stopped` is final; a new start needs a new player.

| Call | Meaning |
|---|---|
| `preload()` | Opens the file and prepares slides 1 and 2 (video: first frame). Safe to call twice; a second caller shares the work. Throws `.stopped` if stopped meanwhile |
| `start(at:loops:events:)` | Works from `idle`, `loading` or `ready`; returns at once. Clamps the slide to 1...count. Sends exactly one `started` (picture set on the view) or `failed` |
| `next()` | One slide on. On the last visible slide: `ended`, once. With `loops`: wraps to 1. While the last slide is still being prepared: ignored, so an impatient press cannot skip it |
| `previous()`, `goTo(slide:)` | Clamped. **If nothing moves, send `positionChanged` again anyway**: the core has just cleared `isAtEnd` and must get it back |
| `stop()` | Silent, idempotent, sends nothing. The view keeps its last picture until released |
| `position` | Last reported position; nil before `started`. `isAtEnd` = on the last slide and not looping |
| `notes(for:)` | Text or nil; never throws |
| `isMuted` | May be set in any state; applies to later playback too |

- **Order:** `started` first, then any number of `positionChanged`, then at most one of `ended` or `failed`, then nothing. Commands after `ended` or `failed` are ignored.
- `positionChanged` is sent when the picture is on the view, not when the key is pressed. For a prepared slide both happen inside the call. Fast presses may skip pictures; only slides shown are reported.
- **At the end:** normally the core sees `isAtEnd` and never sends Next, so the policy and end guard decide. `ended` from a paged player is only the safety net.
- **Degrade rule:** nothing in a player may trap, block the main thread or show UI. No `try!`, `!` or `fatalError`. Every failure becomes `failed(reason)`, or a black slide where the table below says so. `PlayerError.reason` holds no title or path.
- **Hang rule:** a requested slide not shown within 5 s sends `failed` ("slide not ready in time"). The core's own timeout covers `start`.

### Hosting (for M2)

```swift
@MainActor public protocol StagePlayer: Player {
    var view: NSView { get }                       // same object for the player's whole life
    func setOutputPixelSize(_ size: CGSize)        // on display change; re-renders, keeps the old picture meanwhile
    func currentFrame() -> CGImage?                // what is visible now; synchronous, for curtain and freeze stills
    func image(for slide: Int, maxPixelSize: Int) async -> CGImage?  // thumbnails
}
```

M2 puts `view` in its window at any size on black; content is aspect-fit and centred. The view needs no window to work. M2 implements `StageOutput`: in `attach` it hosts the view behind the curtain; on `detach` it may keep the view until `hideCurtain`. `showCurtain` always arrives before `stop`, so `currentFrame()` still works then. Sizes are passed in, not read from the view, because preloading happens before hosting. A mute set in `attach` does not last: the coordinator owns `isMuted`, and sets it again, unmuting too, on every cover change.

### Changes in `PresenterCore`

All additive; the reducer does not change. This code was compiled in a copy of the package with all M1 tests passing, the golden save files included, and driven by fake players (verified).

1. `Item.pdfNotes: PDFNotesPlacement?`, last in the initialiser, default nil. Needed for Beamer decks. Nil is not written, so saves without it are unchanged and old files load; snapshot version stays 1.
2. `Player.swift`:

```swift
/// Where a PDF page carries speaker notes beside the slide (Beamer's "show notes on second screen").
public enum PDFNotesPlacement: String, Codable, Sendable, CaseIterable { case right, left, top, bottom }

public struct MediaTime: Equatable, Sendable {
    public var elapsed: Double
    public var duration: Double
    public init(elapsed: Double, duration: Double) { self.elapsed = elapsed; self.duration = duration }
}

/// Why a player cannot play. `reason` goes to the operator: no titles, no paths.
public enum PlayerError: Error, Equatable, Sendable {
    case fileMissing, unreadable, passwordProtected, empty, unsupported, tooSlow, stopped
    case other(String)

    public var reason: String {
        switch self {
        case .fileMissing: "file missing"
        case .unreadable: "file cannot be read"
        case .passwordProtected: "file needs a password"
        case .empty: "nothing to show in the file"
        case .unsupported: "format not supported"
        case .tooSlow: "slide not ready in time"
        case .stopped: "stopped"
        case .other(let text): text
        }
    }
}

public typealias PlayerEventSink = @MainActor (PlayerEvent) -> Void

@MainActor public protocol Player: AnyObject {
    var slideCount: Int? { get }
    var position: Position? { get }
    var mediaTime: MediaTime? { get }
    var isMuted: Bool { get set }
    func preload() async throws(PlayerError)
    func start(at slide: Int, loops: Bool, events: @escaping PlayerEventSink)
    func next()
    func previous()
    func goTo(slide: Int)
    func stop()
    func notes(for slide: Int) async -> String?
}
```

3. `PlayerCoordinator.swift`. The app owns the coordinator, output and controller, then sets `coordinator.controller`.

```swift
@MainActor public protocol PlayerFactory: AnyObject {
    /// Returns at once. No file is opened or read; path metadata is read, which can wait on a slow volume.
    /// Throws the reason when nothing here plays this item. (Changed in the review fix round, C14; the
    /// coordinator code below still shows the first version's optional result.)
    func makePlayer(for item: Item, mode: PlaybackMode) throws(PlayerError) -> any Player
}

@MainActor public protocol StageOutput: AnyObject {
    /// Called before the player starts, behind the curtain.
    func attach(_ player: any Player, as id: PlaybackID)
    /// The player has stopped. Its last picture may stay until the curtain opens.
    func detach(_ id: PlaybackID)
    /// Curtain, cover, notices, persist and log. Must return at once.
    func handle(_ effect: ShowEffect, state: ShowState)
}

/// Carries the show controller's effects out on players and timers.
@MainActor public final class PlayerCoordinator: @MainActor ShowEffectHandler {
    public weak var controller: ShowController?
    private let factory: any PlayerFactory
    private weak var output: (any StageOutput)?
    private let sleep: @Sendable (Double) async throws -> Void
    private var current: (id: PlaybackID, player: any Player)?
    private var preloaded: (item: Item, player: any Player, task: Task<Void, Never>)?
    private var timers: [TimerID: Task<Void, Never>] = [:]

    public init(factory: any PlayerFactory, output: any StageOutput,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.factory = factory; self.output = output; self.sleep = sleep
    }

    public func handle(_ effect: ShowEffect, state: ShowState) {
        switch effect {
        case .start(let request): start(request, muted: state.outputCover != .none)
        case .send(let id, let command): send(command, to: id)
        case .stop(let id): stop(id)
        case .preload(let item): preload(item)
        case .cancelPreload(let id): if preloaded?.item.id == id { dropPreloaded() }
        case .startTimer(let id, let seconds): startTimer(id, seconds: seconds)
        case .cancelTimer(let id): timers.removeValue(forKey: id)?.cancel()
        case .setCover(let cover):
            current?.player.isMuted = cover != .none
            output?.handle(effect, state: state)
        case .showCurtain, .hideCurtain, .notify, .persist, .log: output?.handle(effect, state: state)
        }
    }

    private func start(_ request: PlaybackRequest, muted: Bool) {
        if let old = current { stop(old.id) }
        guard let player = takePreloaded(for: request) ?? factory.makePlayer(for: request.item, mode: request.mode) else {
            controller?.send(.player(request.id, .failed(reason: PlayerError.unsupported.reason)))
            return
        }
        let id = request.id
        current = (id, player)
        player.isMuted = muted
        output?.attach(player, as: id)
        player.start(at: request.slide, loops: request.loops) { [weak self] event in
            guard let self, current?.id == id else { return }
            controller?.send(.player(id, event))
        }
    }

    private func send(_ command: PlayerCommand, to id: PlaybackID) {
        guard let current, current.id == id else { return }
        switch command {
        case .next: current.player.next()
        case .previous: current.player.previous()
        case .goTo(let slide): current.player.goTo(slide: slide)
        }
    }

    private func stop(_ id: PlaybackID) {
        guard let old = current, old.id == id else { return }
        current = nil
        old.player.stop()
        output?.detach(id)
    }

    private func preload(_ item: Item) {
        dropPreloaded()
        guard let player = factory.makePlayer(for: item, mode: .primary) else {
            controller?.send(.preloadFailed(item.id, reason: PlayerError.unsupported.reason))
            return
        }
        let task = Task { [weak self] in
            do throws(PlayerError) { try await player.preload() } catch {
                guard let self, preloaded?.player === player else { return }
                dropPreloaded()
                controller?.send(.preloadFailed(item.id, reason: error.reason))
            }
        }
        preloaded = (item, player, task)
    }

    /// The core forgets its slot without `cancelPreload` when that item starts, in safe mode too.
    private func takePreloaded(for request: PlaybackRequest) -> (any Player)? {
        guard let held = preloaded, held.item.id == request.item.id else { return nil }
        let item = request.item
        guard request.mode == .primary, held.item.libraryPath == item.libraryPath, held.item.kind == item.kind,
              held.item.pdfNotes == item.pdfNotes else { dropPreloaded(); return nil }
        preloaded = nil
        return held.player
    }

    private func dropPreloaded() {
        guard let held = preloaded else { return }
        preloaded = nil
        held.task.cancel()
        held.player.stop()
    }

    private func startTimer(_ id: TimerID, seconds: Double) {
        timers[id]?.cancel()
        timers[id] = Task { [weak self, sleep] in
            guard (try? await sleep(seconds)) != nil, let self, !Task.isCancelled else { return }
            timers[id] = nil
            controller?.send(.timerFired(id))
        }
    }
}
```

Sound rule built here: a covered stage (black or frozen) is muted (question 1).

### Inside `PresenterPlayers`

```swift
struct PixelSize: Equatable, Sendable { var width: Int; var height: Int }  // each clamped to 1...4096
protocol PageSource: Sendable {
    func open() async throws(PlayerError) -> Int                  // page count, at least 1
    func render(_ page: Int, fitting: PixelSize) async throws(PlayerError) -> CGImage  // 1-based, fully decoded
    func notes(for page: Int) async -> String?
}
@MainActor protocol PageDecoration: AnyObject {                    // used by safe mode only
    func show(page: Int, on layer: CALayer, imageRect: CGRect)
    func layout(imageRect: CGRect)
    func setMuted(_ muted: Bool)
    func stop()
}
public final class PagedPlayer: StagePlayer                        // init(source:outputSize:options:decoration:)
```

`PagedPlayer.pdf(...)`, `.images(...)` and `.safeMode(...)` are the plan's PDFPlayer, ImagePlayer and SafeModePlayer. Each is a `public static func` in an extension in that unit's page-source file, taking `url: URL, outputSize: CGSize, options: PagedOptions = .init()` (PDF also `notes: PDFNotesPlacement?`). `VideoPlayer(url:)` is a separate `StagePlayer`; only it returns a `mediaTime`. `PagedOptions`: `slideDeadline` 5 s, `loopSlideSeconds` 10 (nil: stay), `toleratesBadStartSlide` false.

**Cache:** the wanted slide, one before and two after: at most 4 images. At 3840 × 2160 that is about 33 MB each, 133 MB per player; one live player plus one preload (2 slides) stays near 200 MB (calculated). One render at a time, always choosing the wanted slide first, then +1, −1, +2; so key mashing never builds a queue. Images are drawn into our own bitmap, so nothing is decoded at display time.

**Loop or situational item with several pages:** advances every 10 s and wraps, because the core ignores the clicker there and page 1 would otherwise stay for ever (question 2).

**Logging:** `Logger(subsystem: "app.presenter", category: "players")`: commands, shown slides, failures and render times, with kind and slide number only.

## Players: behaviour and edge cases

| Case | Behaviour |
|---|---|
| **PDF** normal page | Crop box, page rotation applied, white background, annotations drawn |
| Needs a password (`isLocked`) | `failed`, "file needs a password". Owner-password-only files open normally |
| Damaged, empty, missing, zero pages | `PDFDocument` is nil or count 0: `failed` |
| Huge page | Rendered to the output size, so memory is bounded; slow pages meet the 5 s rule |
| Beamer split page | `pdfNotes` names the side holding notes. The audience gets the other half; notes are the text of the notes half. Halves are cut from the page as displayed, after rotation |
| Ordinary PDF notes | Text annotations' contents, joined by line breaks; else nil |
| **Images** path is a file | One slide; unreadable: `failed` |
| Folder | Top level only; no hidden files (also covers `._` files); types ImageIO can read. Sorted by `localizedStandardCompare` ("2" before "10"), ties by plain `<` |
| Folder with nothing usable | `failed`, "nothing to show" |
| Mixed sizes, EXIF rotation | Each aspect-fit; orientation applied |
| Image above 200 megapixels | Treated as unreadable |
| **One bad slide** in a paged deck | Black slide, same numbering, position still reported, logged. If it is the start slide: `failed`, except in safe mode |
| **Video** in the queue | `Position(slide: 1, count: 1, isAtEnd: true)` from the start, so Next means "leave the video" through the end guard (question 3) |
| Runs out | Pauses on the last frame, sends `ended` |
| `previous`, `goTo` | Back to the beginning and plays |
| Not playable, or duration zero or unknown | `failed`. Must be checked **before** creating `AVPlayerLooper`, which raises an exception on zero duration |
| No video track (audio only) | `failed`: the layer would never become ready |
| Fails midway (`failedToPlayToEnd`, item or looper status failed) | `failed`. A stall is only logged |
| Loop | Never sends `ended`; `isAtEnd` false |
| **Safe mode** missing or damaged image | Black slide, speaker can go on; fails only if no image at all is readable |
| No manifest | The folder's images in folder order |
| Overlay video missing or broken | No overlay; the slide image stays |
| Leaving a slide | Its overlays stop. Coming back restarts them |
| Path that leaves the library (`..`, absolute, symlink) | `failed`, "file missing" |

**Safe-mode input, provisional until S6 and M7.** `manifest.json` in the item's safe-mode folder:

```json
{"version": 1, "slides": [{"image": "001.png", "notes": "text", "overlays": [
  {"video": "media/clip.mp4", "x": 0.1, "y": 0.2, "width": 0.5, "height": 0.4, "loops": false}]}]}
```

Fractions of the slide image, origin top left. `notes` and `overlays` optional. Overlays start when the slide appears; "start on click" is not represented. The Swift type stays in `PresenterPlayers`; M7 moves it to the core when it writes the file.

## API facts

| Fact | Status |
|---|---|
| `PDFPage.draw(with:to:)` honours rotation and crop box and clears no background; works on a `DispatchSerialQueue` actor off the main thread | verified, probe and header |
| `PDFDocument(url:)` is nil for truncated, garbage, empty, missing and raw zero-page files; user password gives `isLocked`, owner-only does not | verified, probe |
| `PDFDocument().write` produces **one** page, so it is no zero-page fixture; use raw PDF bytes | verified, probe |
| `selection(for:)` on half a page returns only that half's text | verified, probe |
| Beamer two-screen pages have double width with notes on the right by default; left, top and bottom are options | verified in the Beamer guide source on CTAN |
| 4K render of a page with 5,000 shapes: about 0.2 s. So prepared slides are required for 50 ms | verified, probe |
| `CGImageSourceCreateThumbnailAtIndex` applies orientation with `...WithTransform`, does not upscale, returns nil for junk; 108-megapixel PNG took 0.39 s | verified, probe |
| `AVPlayerLayer.isReadyForDisplay` becomes true with no window, paused (0.13 s) | verified, probe |
| `didPlayToEndTime` arrives; the player pauses at the end | verified, probe |
| `AVPlayerItemVideoOutput` gives the last frame after the end at `currentTime()`; `AVPlayerLayer.displayedPixelBuffer()` returned nil without a window | verified, probe |
| `AVPlayerLooper`: "not guaranteed to be gapless"; outputs must be added to each item in `loopingPlayerItems` | verified, header |
| Looper with a 1 s H.264 clip, with and without audio: 33 to 35 ms between frames at each of 5 loop points, the same as inside the clip (30 fps) | verified, probe; sound not checked |
| `AVPlayerItem.status` stayed ready for a file whose middle bytes were overwritten; it played to the end with no error. Damage inside a video may therefore not be reported | verified, one probe |
| `isPlayable` false for garbage and for a truncated file | verified, probe |
| `NSView` with a `CALayer` renders into a bitmap with no `NSApplication` | verified, probe |

## Risks

1. **A crash inside PDFKit or a decoder kills The Presenter**; no Swift code can catch it. Mitigation is outside M4: ingest renders every page once (M7) and relaunch (M9).
2. **Real display timing is unknown.** The 50 ms test measures up to handing the picture to Core Animation, not the projector. A 4K upload could still drop a frame.
3. **Gapless looping** is proven for one small clip on one Mac, not for long, variable-rate or HEVC files, nor by ear.
4. A Beamer deck nobody marked shows its notes to the audience. Preflight should flag pages wider than 2.4:1 (M7).

## Units of work

Branches `feat/m4-<n>-<name>`, one pull request each. `core` = `Packages/PresenterCore`, `players` = `Packages/PresenterPlayers`; new files go under their `Sources/<name>/` and `Tests/<name>Tests/`.

Accepted when `swift test --package-path <package>` exits 0 for each package touched with no warnings from our files, the listed tests exist, the import guard passes, and tests leave no temporary files. All test players are muted. Tests wait on conditions with a time limit, never a bare sleep.

| Unit | Model | Depends on |
|---|---|---|
| U0 merge scaffold | orchestrator | none |
| U1 protocol and item option | sonnet/low | none |
| U2 coordinator | sonnet/high | U1 |
| U3 paged player | opus/medium | U0, U1 |
| U4 PDF | sonnet/high | U3 |
| U5 images | sonnet/medium | U3 |
| U6 video | opus/medium | U3 |
| U7 safe mode | sonnet/high | U5, U6 |
| U8 factory, timing, end to end | sonnet/high | U2, U4 to U7 |

U2 and U3 can run together, then U4, U5 and U6 together.

**U0.** Merge `fix/p0.0-review` into the M4 branch (it contains `chore/p0.0-packages` plus the widened import guard). Check: `scripts/test.sh` passes for six packages. Until PR #10 merges, M4 pull requests will also show its files.

**U1.** Owns `core/Player.swift`, the `Item.swift` change, `PlayerTests.swift`; adds rows to `PersistenceTests.swift`. Tests: old golden files still decode and encode unchanged; an item with `pdfNotes` round-trips; stored names of `PDFNotesPlacement`; every `PlayerError` has a non-empty reason.

**U2.** Owns `core/PlayerCoordinator.swift`, `PlayerCoordinatorTests.swift` (fake player, factory, output, manual sleep). Tests: attach before start; stop then detach; late events from a stopped player dropped; matching preload reused; preload dropped and stopped for safe mode, changed path or changed `pdfNotes`; preload failure reported once and not after cancel; start during a running preload; no factory match goes down the failure ladder without recursion trouble; timers fire once and cancelled ones never; mute follows cover, also for a player started under black.

**U3.** Owns `players/StagePlayer.swift`, `PageSource.swift`, `PagedPlayer.swift`, `PageView.swift`, `PlayerLog.swift`; tests `PagedPlayerTests.swift`, `TestImages.swift` (four-colour image, pixel reader). Uses a fake source with controllable delays. Tests: a table of every command × (first, middle, last, single page) × loops; event order; repeat of `positionChanged` when nothing moves; Next while the last slide is pending does nothing; mashing 20 times renders at most the shown window plus what was in flight; cache never above 4; deadline; bad slide black, bad start slide fails; stop in every state is silent; start during preload opens once; auto-advance; resize keeps the picture; aspect-fit checked by rendering the layer into a bitmap.

**U4.** Owns `players/PDFPageSource.swift`, `PDFPageSourceTests.swift`. Tests generate PDFs with `CGContext`: colours at four corners for rotation 0/90/180/270 with and without crop box; each `pdfNotes` side, also on a rotated page; notes text; annotation notes; every failure row; a 14,400-point page stays within the output size.

**U5.** Owns `players/ImagePageSource.swift`, `ImagePageSourceTests.swift`. Tests: order of 1, 2, 10; hidden files, text files and subfolders skipped; EXIF orientation 6; mixed sizes; single file; every failure row.

**U6.** Owns `players/VideoPlayer.swift`, `VideoView.swift`, `VideoPlayerTests.swift`, `TestMovie.swift` (`AVAssetWriter`, 64 × 64, up to 1 s, no binary fixture). Tests: started once with a real `currentFrame()`; ends once and holds the last frame; previous replays; loop passes two loop points with no `ended` and frames from the start of the clip again; mute before and during; garbage, truncated, audio-only; stop during loading; a clip with a 90° `preferredTransform` gives an upright `currentFrame()` (the output buffer is probably unrotated: not verified). Loop gap is printed, not asserted. Suite under 15 s, serialised.

**U7.** Owns `players/SafeModeManifest.swift`, `SafeModePageSource.swift`, `VideoOverlays.swift`, `SafeModeTests.swift`. Tests: with and without manifest; every safe-mode row; overlay rectangle for a slide narrower and wider than the view; overlay stops on leaving; damaged or newer manifest falls back to folder order.

**U8.** Owns `players/OwnPlayerFactory.swift` (`libraryRoot`, `outputPixelSize`, path check), `OwnPlayerFactoryTests.swift`, `SwitchTimeTests.swift`, `ShowRunTests.swift`; ticks M4 in the work plan except the display part. Returns nil for primary PowerPoint, Keynote and HTML. End to end: real `ShowController` and coordinator with a fake output run loop video → PDF → images → video → loop, plus a damaged PDF falling to safe mode.

## Test plan: the 50 ms number

`SwitchTimeTests`: a generated 31-page PDF at 3840 × 2160. For 30 Next and 30 Previous: wait until the neighbour is prepared, **time only the call** `next()` or `previous()`, and check that on return the view's layer holds the new image and `positionChanged` has arrived.

- **Fails if** the event did not arrive inside the call, or the median is 50 ms or more.
- **Printed only:** maximum, and preparation time per slide. One slow run on a busy Mac must not fail the suite.
- Not covered: time to the projector. M2 measures that.

## Questions

None blocks a start; each default is built.

| # | Question | Default | If not |
|---|---|---|---|
| 1 | Sound while the stage is black or frozen? | Muted for both; the video runs on underneath | Mute only under black: one line in the coordinator |
| 2 | A PDF or image folder used as loop: how long per slide? | 10 s, then wraps | Other value, or stay on slide 1 |
| 3 | Next during a queue video? | Leaves the video; with the end guard on it takes two presses | Ignore Next until it ends: `isAtEnd` false and Next ignored in `VideoPlayer` |
| 4 | Does the loop video play its own sound? | Yes | Mute when `loops` |
| 5 | Beamer notes: detect or mark? | The operator marks the deck; preflight suggests it (M7) | Detecting risks cutting a very wide normal slide in half |
| 6 | Password-protected PDF? | Refused with a clear reason; ask the speaker for an open copy | Password prompt at import (M7) |

## Not verified

- Anything on a real display: the picture in M2's window, 4K timing, tearing, colour.
- Real speaker decks, real Beamer PDFs, long, HEVC, ProRes, HDR or variable-rate video, and sound at the loop point.
- macOS 14 and 15 (issue #2); a machine with no logged-in graphical session.
- Overlay format against real PowerPoint exports (S6).
- That engines fit `Player`: S2 and S3 live results are still open. The likely gap is `isAtEnd`, which the contract already allows to be unknown.

## Changes after U2 and U3 (orchestrator, 2026-12-22)

Confirmed as built; later units follow them.

- **C1, `preload()` may arrive late.** The coordinator's preload task can get its turn after `start()` or `stop()`. On a playing player `preload()` is harmless (no reset); on a stopped one it throws `.stopped`. Applies to `VideoPlayer` (U6) too.
- **C2, the 5 s deadline is not restarted by a press.** Otherwise a hung render stays hidden while someone keeps pressing. It restarts only when the renderer finishes another slide meanwhile, so a slide fails at the latest just under 10 s after its press.
- **C3, commands between `start` and `started` are ignored**, and Next on a last slide that is still being prepared is ignored when looping too.
- **C4, `preload()` throws if slide 1 is unreadable** unless the source sets `toleratesBadStartSlide`; a failed open is not retried.
- **C5, `currentFrame()`** returns the slide without black bars; a black slide returns a 1 × 1 black image; nil means nothing was shown yet. It does not include overlay videos (U7 must compose them if the curtain needs them).
- **C6, page sources are actors.** `render` is called once at a time; `notes` may arrive during a render. "Fails only if no image is readable" (safe mode) is decided in the source's `open`. Overlay rectangles have their origin at the bottom left; the manifest uses the top left.
- **C7, logging.** The coordinator writes no log of its own; it forwards the core's `.log` effect to `StageOutput`.
- **Known until M5 and M6:** if the factory returns nil for primary PowerPoint and Keynote, each upcoming deck of that kind shows a "preload failed: format not supported" notice (reasoned, not tested). U8 must say what the operator sees.
- **C8, PDF comments and popups stay off the stage** (orchestrator, after U4; corrects "annotations are drawn"). `Text` annotations (comments) and every `Popup` annotation are hidden in the audience picture; a popup saved open would otherwise paint the comment's text on the slide. Comment text stays available as speaker notes. Other annotations are drawn. Known limit: PDFKit adds a small marker square beside a highlight without an appearance stream.
- **C9, PDF failures as built.** A zero-page file is refused as `.unreadable` (PDFKit returns nil for it, as for a damaged file). A damaged page tree that claims more pages than it has gives blank white pages, not an error.
- **C10, images as built.** A truncated image is not detected (ImageIO still returns a picture); preflight (M7) should catch it. Types are decided by file extension; symbolic links inside a folder are skipped; more than 8 bits per channel is flattened to 8.
- **C11, video as built** (orchestrator, after U6). A first frame that does not arrive within 5 s of the file being open fails with "slide not ready in time" (start and preload). A truncated file with its index at the front sends `started`, then `failed`. The video output buffer is not rotated; `currentFrame()` applies the track's transform (tested). Failure reasons: `.empty` for audio only, no enabled video track or no duration; `.unsupported` for tracks that are not playable; `.fileMissing`; `.unreadable` otherwise. `next`, `previous` or `goTo` on a loop rebuilds the looper. For M2: `AVPlayer` does not keep the display awake by default on macOS; the first `currentFrame()` in the process took 46 and 78 ms on the main thread in the coder's probes.
- **C12, safe mode as built** (orchestrator, after U7). The manifest (provisional, version 1) has no mute flag: sound follows the player's `isMuted`. A listed image that is missing or refused gives a black slide and keeps the numbering; if no listed image is readable the deck fails and does not fall back to other images in the folder. An empty `slides` list or any version other than 1 falls back to folder order. A black slide still plays its videos. Manifest file names must stay inside the folder; the factory (U8) checks the folder itself. `currentFrame()` shows the slide image without overlay videos, so a curtain or freeze still shows the slide only (M2 decides whether that is enough). `VideoPlayer.player` is used by the overlays; U8 corrects its "For tests" comment.
- **C13, known limit: editing the next deck's notes option discards its preload** (review finding K1). The deck then opens cold behind the curtain; the picture is right, only slower. Not fixed in M4, because the fix belongs in the M1 reducer (request a new preload when the held item's player-relevant fields change).
  Fixed in M1 since: see `work-tracker/M1-repreload/spec.md`.
- **C14, the factory says why** (review K2 to K4). `makePlayer` throws a `PlayerError`: `.unsupported` for PowerPoint, Keynote and HTML primaries, `.fileMissing` for a refused or missing path or safe mode without assets; the coordinator passes the reason on. The kind is checked first, so an engine item whose path also leaves the library reads "format not supported". "Known until M5 and M6" above therefore reads "throws `.unsupported`" where it says "returns nil".
- **C15, the slide deadline** (review P1; corrects C2 as built). A running deadline restarts whenever any render ends, thumbnails included; a press never restarts it; a hung render still fails after 5 s, and a slide fails at the latest just under 10 s after its press.
- **C16, video after the review** (V1 to V4; extends C11). A video starts at its first real frame and a loop repeats from there, so sound before the first picture is not heard. `started` waits about 30 ms after the layer reports ready, because the layer reports ready before it draws (a timing margin measured on one Mac, not a guarantee). A restarted loop keeps its old picture until the new one is there. `currentFrame()` is nil until `started`. Reference movies are refused at once ("video is only a link to another file"); a fragmented MP4 plays. A still that has to be drawn is capped at 4096 per side. Overlay videos start one after another, at most 8 per slide; the rest are logged as a count and readable as `VideoOverlays.leftOut` (M7's preflight should report them). The video test suite takes about 21 s, over the 15 s this spec asked for.
