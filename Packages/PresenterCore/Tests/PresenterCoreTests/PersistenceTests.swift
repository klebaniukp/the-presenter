import Foundation
import Testing
@testable import PresenterCore

private let savedAt = Date(timeIntervalSince1970: 1_800_000_000.5)

// MARK: - Restore

/// What restoring a column must give. `deck` and `slide` describe `lastPresented`, and `interrupted` too unless
/// `starting` names a deck that was only starting, at slide 1.
struct RestoreCase: Sendable, CustomTestStringConvertible {
    let column: Column
    let anchor: Item?
    let deck: Item?
    let slide: Int
    let interrupted: Bool
    let starting: Item?
    let token: UInt64
    var testDescription: String { "\(column)" }

    init(_ column: Column, anchor: Item? = nil, deck: Item? = nil, slide: Int = 0, interrupted: Bool = false,
         starting: Item? = nil, token: UInt64) {
        self.column = column; self.anchor = anchor; self.deck = deck; self.slide = slide
        self.interrupted = interrupted; self.starting = starting; self.token = token
    }

    static let all: [RestoreCase] = [
        .init(.N, token: 0),
        .init(.L, token: 1),
        .init(.S, token: 1),
        .init(.T, starting: .A, token: 2), // nobody has seen a deck yet, so the queue has not moved
        .init(.TL, anchor: .A, deck: .A, slide: 4, token: 3), // the loop was starting: A had been left
        .init(.P, anchor: .A, deck: .A, slide: 4, interrupted: true, token: 2),
        .init(.E, anchor: .A, deck: .A, slide: 10, interrupted: true, token: 2),
        .init(.G, anchor: .A, deck: .A, slide: 10, interrupted: true, token: 3),
        .init(.X, anchor: .A, deck: .A, slide: 10, interrupted: true, token: 3),
        .init(.BP, anchor: .A, deck: .A, slide: 4, interrupted: true, token: 2),
        .init(.BT, starting: .A, token: 2),
        .init(.FP, anchor: .A, deck: .A, slide: 4, interrupted: true, token: 2),
        .init(.FX, anchor: .A, deck: .A, slide: 10, interrupted: true, token: 3),
    ]

    var expected: ShowState {
        var state = ShowState(show: .fixture)
        state.queueAnchor = anchor?.id
        state.lastPresented = deck.map { ResumePoint(item: $0, slide: slide) }
        state.lastToken = token
        return state
    }

    var expectedInterrupted: ResumePoint? {
        if let starting { return ResumePoint(item: starting, slide: 1) }
        return interrupted ? expected.lastPresented : nil
    }

    func restored() throws -> RestoredShow {
        try ShowSnapshot.decode(ShowSnapshot.encode(column.state, savedAt: savedAt))
    }
}

@Test func restoreCasesCoverEveryColumn() {
    #expect(RestoreCase.all.map(\.column) == Column.allCases)
}

@Test(arguments: RestoreCase.all)
func restore(testCase: RestoreCase) throws {
    let saved = testCase.column.state
    #expect(try JSONDecoder().decode(ShowState.self, from: JSONEncoder().encode(saved)) == saved)

    let restored = try testCase.restored()
    #expect(restored.state == testCase.expected)
    #expect(restored.interrupted == testCase.expectedInterrupted)
    #expect(restored.state.content == .empty)
    #expect(restored.state.cover == .none)
    #expect(restored.state.phase == .black)
    #expect(restored.state.preload == nil)
}

@Test(arguments: RestoreCase.all)
func afterRestore(testCase: RestoreCase) throws {
    let state = try testCase.restored().state
    let next = PlaybackID(testCase.token + 1)

    // Nothing is on, so whatever the old process's players and timers still report is stale.
    func expectOldEventsStale(_ state: ShowState, upTo last: UInt64) {
        for token in 0..<last {
            let id = PlaybackID(token + 1)
            let late: [ShowEvent] = [
                .player(id, .started(Position(slide: 2))), .player(id, .positionChanged(Position(slide: 2))),
                .player(id, .ended), .player(id, .failed(reason: "late")),
                .timerFired(.transition(id)), .timerFired(.endGuard(token + 1)),
            ]
            for event in late {
                let step = state.step(event)
                #expect(step.outcome == .ignored(.stale), "\(event)")
                #expect(step.state == state, "\(event)")
            }
        }
    }
    expectOldEventsStale(state, upTo: testCase.token + 1)

    let loop = state.step(.command(.goLoop))
    #expect(loop.effects.contains(.start(PlaybackRequest(id: next, item: .L, mode: .primary, slide: 1, loops: true))))
    #expect(loop.state.started().phase == .loop)
    expectOldEventsStale(loop.state, upTo: testCase.token)

    let queued = state.step(.command(.goNextInQueue))
    let following: Item = testCase.anchor == nil ? .A : .B
    #expect(queued.effects.contains(.start(PlaybackRequest(id: next, item: following, mode: .primary, slide: 1, loops: false))))

    guard let resume = testCase.expectedInterrupted ?? testCase.expected.lastPresented else { return }
    let resumed = state.step(.command(.returnTo(resume.item.id, slide: resume.slide)))
    let request = PlaybackRequest(id: next, item: resume.item, mode: .primary, slide: resume.slide, loops: false)
    #expect(resumed.effects.contains(.start(request)))
    expectOldEventsStale(resumed.state, upTo: testCase.token)
    let shown = resumed.state.started()
    #expect(shown.phase == .presenting)
    #expect(shown.playback?.position.slide == resume.slide)
}

/// A crash while B starts: B is reported as interrupted, and A is still the deck the audience saw last.
@Test func deckSeenBeforeTheOneStarting() throws {
    var show = Show.fixture
    show.queue = [.B, .C]
    let saved = Column.P.state.after(.showEdited(show)).after(.command(.goNextInQueue))
    let restored = try ShowSnapshot.decode(ShowSnapshot.encode(saved, savedAt: savedAt))
    #expect(restored.interrupted == ResumePoint(item: .B, slide: 1))
    #expect(restored.state.lastPresented == ResumePoint(item: .A, slide: 4))
    let resumed = restored.state.after(.command(.goLoop)).after(.command(.returnTo(Item.A.id, slide: 4)))
    #expect(resumed.playback?.item == .A)
    #expect(resumed.playback?.position.slide == 4)
}

/// Next in queue after the restart starts the deck nobody saw; one that was seen and was recovering is behind us.
@Test(arguments: [
    ("the first deck", Column.T.state, nil, Item.A),
    ("a later deck", Column.P.state.after(.command(.goNextInQueue)), Item.A.id, .B),
    ("retrying in safe mode", Column.P.state.after(.command(.goNextInQueue)).failed(), Item.A.id, .B),
    ("recovering a deck that was seen", Column.P.state.failed(), Item.A.id, .B),
    ("the loop starting after a deck", Column.TL.state, Item.A.id, .B),
] as [(String, ShowState, ItemID?, Item)])
func queueAfterACrashDuringAStart(name: String, saved: ShowState, anchor: ItemID?, next: Item) throws {
    let restored = try ShowSnapshot.decode(ShowSnapshot.encode(saved, savedAt: savedAt)).state
    #expect(restored.queueAnchor == anchor, "\(name)")
    let queued = restored.after(.command(.goLoop)).started().after(.command(.goNextInQueue))
    #expect(queued.playback?.item == next, "\(name)")
}

/// The slide asked for is resumed, not one the player passed while it was starting.
@Test func interruptedStartKeepsTheRequestedSlide() throws {
    let saved = Column.L.state.after(.command(.returnTo(Item.A.id, slide: 7))).positionChanged(1)
    let restored = try ShowSnapshot.decode(ShowSnapshot.encode(saved, savedAt: savedAt))
    #expect(restored.interrupted == ResumePoint(item: .A, slide: 7))
}

/// The inputs are saved under a key of their own, version 1 still; restoring gives the edited item and no mark.
@Test func outdatedDeckIsSavedAndRestored() throws {
    let saved = Column.P.state.after(.showEdited(Show.fixture.replacing(.A.moved)))
    let data = try ShowSnapshot.encode(saved, savedAt: savedAt)
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains(#""loaded":{"kind":"powerpoint","path":"items\/A"}"#))
    #expect(text.hasSuffix(#""version":1}"#))
    #expect(try JSONDecoder().decode(ShowState.self, from: JSONEncoder().encode(saved)) == saved)

    let restored = try ShowSnapshot.decode(data)
    #expect(restored.interrupted == ResumePoint(item: .A.moved, slide: 4))
    let resumed = restored.state.after(.command(.returnTo(Item.A.id, slide: 4)))
    #expect(resumed.playback?.item == .A.moved)
    #expect(resumed.playback?.isOutdated == false)
}

@Test func restoredShowIsNormalised() throws {
    var saved = ShowState(show: .fixture)
    saved.show.queue = [.A, .B, .A]
    saved.show.settings = ShowSettings(endGuardSeconds: 1e300, transitionTimeoutSeconds: 1e300)
    let restored = try ShowSnapshot.decode(ShowSnapshot.encode(saved, savedAt: savedAt)).state.show
    #expect(restored.queue == [.A, .B])
    #expect(restored.settings == ShowSettings(endGuardSeconds: 60, transitionTimeoutSeconds: 300))
}

/// The largest token accepted still leaves room to count on.
@Test func largestToken() throws {
    var saved = Column.P.state
    saved.lastToken = ShowSnapshot.maxToken
    let restored = try ShowSnapshot.decode(ShowSnapshot.encode(saved, savedAt: savedAt)).state
    #expect(restored.after(.command(.goLoop)).currentID == PlaybackID(ShowSnapshot.maxToken + 1))
}

@Test func returnToADeckThatWasRemovedBeforeTheCrash() throws {
    var show = Show.fixture
    show.queue = [.B, .C]
    let saved = Column.P.state.after(.showEdited(show))
    let restored = try ShowSnapshot.decode(ShowSnapshot.encode(saved, savedAt: savedAt))
    #expect(restored.interrupted == ResumePoint(item: .A, slide: 4))
    let resumed = restored.state.after(.command(.returnTo(Item.A.id, slide: 4)))
    #expect(resumed.playback?.item == .A)
    #expect(resumed.playback?.position.slide == 4)
}

// MARK: - Golden files

/// A saved file of version 1, the state that wrote it and what restoring it gives.
/// If a change breaks one of these, files already on disk are broken too: decide about the version first.
struct GoldenFile: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let json: String
    let saved: ShowState
    let restored: RestoredShow
}

private func uuid(_ last: Int) -> ItemID { ItemID(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(last)")!) }

private let walkIn = Item(id: uuid(1), title: "Walk-in", kind: .video, source: SourceFile(originalPath: "media/walk-in.mp4"),
                          libraryPath: "items/walk-in")
private let sponsors = Item(id: uuid(2), title: "Sponsors", kind: .images, source: SourceFile(originalPath: "media/sponsors"),
                            libraryPath: "items/sponsors", preflight: PreflightResult(status: .green))
private let opening = Item(id: uuid(3), title: "Opening", kind: .powerpoint,
                           source: SourceFile(originalPath: "decks/opening.pptx", checksum: "abc123"),
                           libraryPath: "items/opening", safeMode: SafeModeAssets(directory: "items/opening/safe", slideCount: 10),
                           preflight: PreflightResult(status: .amber, issues: ["missing font"]), endPolicy: .hold)
private let closing = Item(id: uuid(4), title: "Closing", kind: .keynote, source: SourceFile(originalPath: "decks/closing.key"),
                           libraryPath: "items/closing")

/// Every stored field has a value, so none can be renamed unnoticed.
private let showingGolden: GoldenFile = {
    let show = Show(loop: walkIn, situational: sponsors, isSituationalArmed: true, queue: [opening, closing],
                    settings: ShowSettings(defaultEndPolicy: .fallback, endGuardSeconds: 2.5, transitionTimeoutSeconds: 8))
    var saved = ShowState(show: show)
    saved.content = .showing(Playback(id: PlaybackID(7), source: .item, item: opening, mode: .safeMode,
                                      position: Position(slide: 4, count: 10, isAtEnd: true), hasEnded: true, endGuard: 6))
    saved.cover = .black
    saved.queueAnchor = opening.id
    saved.lastPresented = ResumePoint(item: closing, slide: 3)
    saved.preload = PreloadSlot(itemID: closing.id, libraryPath: closing.libraryPath)
    saved.lastToken = 7

    var restored = ShowState(show: show)
    restored.queueAnchor = opening.id
    restored.lastPresented = ResumePoint(item: opening, slide: 4)
    restored.lastToken = 7
    return GoldenFile(testDescription: "a deck showing", json: #"""
        {"savedAt":1800000000.5,"state":{"content":{"showing":{"_0":{"endGuard":6,"hasEnded":true,"id":{"rawValue":7},"item":{"endPolicy":"hold","id":"00000000-0000-0000-0000-000000000003","kind":"powerpoint","libraryPath":"items\/opening","preflight":{"issues":["missing font"],"status":"amber"},"safeMode":{"directory":"items\/opening\/safe","slideCount":10},"source":{"checksum":"abc123","originalPath":"decks\/opening.pptx"},"title":"Opening"},"mode":"safeMode","position":{"count":10,"isAtEnd":true,"slide":4},"source":"item"}}},"cover":"black","lastPresented":{"item":{"id":"00000000-0000-0000-0000-000000000004","kind":"keynote","libraryPath":"items\/closing","preflight":{"issues":[],"status":"unchecked"},"source":{"originalPath":"decks\/closing.key"},"title":"Closing"},"slide":3},"lastToken":7,"preload":{"itemID":"00000000-0000-0000-0000-000000000004","libraryPath":"items\/closing"},"queueAnchor":"00000000-0000-0000-0000-000000000003","show":{"isSituationalArmed":true,"loop":{"id":"00000000-0000-0000-0000-000000000001","kind":"video","libraryPath":"items\/walk-in","preflight":{"issues":[],"status":"unchecked"},"source":{"originalPath":"media\/walk-in.mp4"},"title":"Walk-in"},"queue":[{"endPolicy":"hold","id":"00000000-0000-0000-0000-000000000003","kind":"powerpoint","libraryPath":"items\/opening","preflight":{"issues":["missing font"],"status":"amber"},"safeMode":{"directory":"items\/opening\/safe","slideCount":10},"source":{"checksum":"abc123","originalPath":"decks\/opening.pptx"},"title":"Opening"},{"id":"00000000-0000-0000-0000-000000000004","kind":"keynote","libraryPath":"items\/closing","preflight":{"issues":[],"status":"unchecked"},"source":{"originalPath":"decks\/closing.key"},"title":"Closing"}],"settings":{"defaultEndPolicy":"fallback","endGuardSeconds":2.5,"transitionTimeoutSeconds":8},"situational":{"id":"00000000-0000-0000-0000-000000000002","kind":"images","libraryPath":"items\/sponsors","preflight":{"issues":[],"status":"green"},"source":{"originalPath":"media\/sponsors"},"title":"Sponsors"}}},"version":1}
        """#, saved: saved, restored: RestoredShow(state: restored, interrupted: ResumePoint(item: opening, slide: 4)))
}()

private let transitioningGolden: GoldenFile = {
    let show = Show(settings: ShowSettings(endGuardSeconds: nil))
    var saved = ShowState(show: show)
    saved.content = .transitioning(Transition(from: .situational, to: Playback(
        id: PlaybackID(2), source: .loop, item: walkIn, mode: .primary, position: Position(slide: 1)), anchorBefore: opening.id))
    saved.cover = .frozen
    saved.lastToken = 2

    var restored = ShowState(show: show)
    restored.lastToken = 2
    return GoldenFile(testDescription: "a loop starting", json: #"""
        {"savedAt":1800000000.5,"state":{"content":{"transitioning":{"_0":{"anchorBefore":"00000000-0000-0000-0000-000000000003","from":"situational","to":{"hasEnded":false,"id":{"rawValue":2},"item":{"id":"00000000-0000-0000-0000-000000000001","kind":"video","libraryPath":"items\/walk-in","preflight":{"issues":[],"status":"unchecked"},"source":{"originalPath":"media\/walk-in.mp4"},"title":"Walk-in"},"mode":"primary","position":{"isAtEnd":false,"slide":1},"source":"loop"}}}},"cover":"frozen","lastToken":2,"show":{"isSituationalArmed":false,"queue":[],"settings":{"defaultEndPolicy":"nextInQueue","transitionTimeoutSeconds":10}}},"version":1}
        """#, saved: saved, restored: RestoredShow(state: restored, interrupted: nil))
}()

@Test(arguments: [showingGolden, transitioningGolden])
func golden(file: GoldenFile) throws {
    #expect(try ShowSnapshot.decode(Data(file.json.utf8)) == file.restored)
    #expect(String(decoding: try ShowSnapshot.encode(file.saved, savedAt: savedAt), as: UTF8.self) == file.json)
    // Restoring drops most of the state, so compare what the file holds with what wrote it as well.
    struct Envelope: Decodable { let state: ShowState }
    #expect(try JSONDecoder().decode(Envelope.self, from: Data(file.json.utf8)).state == file.saved)
}

/// The stored enum cases the golden files do not all contain. A renamed case cannot read old files.
private let storedCaseNames: [(stored: [String], expected: [String])] = [
    (ItemKind.allCases.map(\.rawValue), ["powerpoint", "keynote", "pdf", "video", "images", "html"]),
    (EndOfDeckPolicy.allCases.map(\.rawValue), ["nextInQueue", "fallback", "hold", "black"]),
    ([PreflightStatus.unchecked, .green, .amber, .red].map(\.rawValue), ["unchecked", "green", "amber", "red"]),
    ([ContentSource.loop, .situational, .item].map(\.rawValue), ["loop", "situational", "item"]),
    ([PlaybackMode.primary, .safeMode].map(\.rawValue), ["primary", "safeMode"]),
    ([Cover.none, .black, .frozen].map(\.rawValue), ["none", "black", "frozen"]),
    ([ShowPhase.loop, .situational, .presenting, .transitioning, .black, .frozen].map(\.rawValue),
     ["loop", "situational", "presenting", "transitioning", "black", "frozen"]),
    (PDFNotesPlacement.allCases.map(\.rawValue), ["right", "left", "top", "bottom"]),
]

@Test(arguments: storedCaseNames)
func storedNames(stored: [String], expected: [String]) {
    #expect(stored == expected)
}

@Test func emptyContentIsStoredByName() throws {
    #expect(String(decoding: try JSONEncoder().encode(Content.empty), as: UTF8.self) == #"{"empty":{}}"#)
}

@Test(arguments: PDFNotesPlacement.allCases)
func pdfNotesRoundTrips(placement: PDFNotesPlacement) throws {
    var item = closing
    item.pdfNotes = placement
    let data = try ShowSnapshot.encode(ShowState(show: Show(queue: [item])), savedAt: savedAt)
    #expect(String(decoding: data, as: UTF8.self).contains(#""pdfNotes":"\#(placement.rawValue)""#))
    #expect(try ShowSnapshot.decode(data).state.show.queue == [item])
}

// MARK: - Unreadable data

struct ErrorCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let json: String
    let error: ShowSnapshotError

    init(_ name: String, _ json: String, _ error: ShowSnapshotError = .corrupt) {
        testDescription = name; self.json = json; self.error = error
    }

    /// The golden file with every `text` replaced. `text` must be in it, or the row would test nothing.
    init(_ name: String, replacing text: String, with replacement: String, _ error: ShowSnapshotError = .corrupt) {
        precondition(showingGolden.json.contains(text), "not in the golden file: \(text)")
        self.init(name, showingGolden.json.replacingOccurrences(of: text, with: replacement), error)
    }
}

@Test(arguments: [
    ErrorCase("empty data", ""),
    ErrorCase("an open brace", "{"),
    ErrorCase("an array", "[]"),
    ErrorCase("null", "null"),
    ErrorCase("cut off", String(showingGolden.json.dropLast())),
    ErrorCase("version 0", #"{"version":0}"#),
    ErrorCase("version 1 and nothing else", #"{"version":1}"#),
    ErrorCase("version 1, broken state", #"{"savedAt":0,"state":{},"version":1}"#),
    ErrorCase("no version", replacing: #","version":1}"#, with: "}"),
    ErrorCase("version as text", replacing: #""version":1}"#, with: #""version":"1"}"#),
    ErrorCase("no savedAt", replacing: #""savedAt":1800000000.5,"#, with: ""),
    ErrorCase("no lastToken", replacing: #""lastToken":7,"#, with: ""),
    ErrorCase("largest lastToken there is", replacing: #""lastToken":7"#, with: #""lastToken":18446744073709551615"#),
    ErrorCase("one below it", replacing: #""lastToken":7"#, with: #""lastToken":18446744073709551614"#),
    ErrorCase("lastToken just above the bound", replacing: #""lastToken":7"#, with: #""lastToken":\#(ShowSnapshot.maxToken + 1)"#),
    ErrorCase("no queue", replacing: #""queue":"#, with: #""other":"#),
    ErrorCase("no title", replacing: #""title":"#, with: #""name":"#),
    ErrorCase("no hasEnded", replacing: #""hasEnded":true,"#, with: ""),
    ErrorCase("unknown item kind", replacing: #""kind":"keynote""#, with: #""kind":"prezi""#),
    ErrorCase("unknown end policy", replacing: #""endPolicy":"hold""#, with: #""endPolicy":"rewind""#),
    ErrorCase("unknown preflight status", replacing: #""status":"amber""#, with: #""status":"blue""#),
    ErrorCase("unknown content", replacing: #""showing":"#, with: #""rewinding":"#),
    ErrorCase("unknown source", replacing: #""source":"item""#, with: #""source":"guest""#),
    ErrorCase("unknown mode", replacing: #""mode":"safeMode""#, with: #""mode":"turbo""#),
    ErrorCase("unknown cover", replacing: #""cover":"black""#, with: #""cover":"white""#),
    ErrorCase("version 2", #"{"version":2}"#, .newerVersion(2)),
    ErrorCase("version 2, unknown content", #"{"state":["new"],"version":2}"#, .newerVersion(2)),
    ErrorCase("a later version of a good file", replacing: #""version":1}"#, with: #""version":99}"#, .newerVersion(99)),
])
func errors(testCase: ErrorCase) {
    #expect(throws: testCase.error) { try ShowSnapshot.decode(Data(testCase.json.utf8)) }
}

// MARK: - Size

/// The show is saved on every slide change, so the file has to stay small and grow with the queue only.
@Test func sizeGrowsWithTheQueue() throws {
    func size(items: Int) throws -> Int {
        let queue = (0..<items).map { _ in
            Item(title: opening.title, kind: opening.kind, source: opening.source, libraryPath: opening.libraryPath,
                 safeMode: opening.safeMode, preflight: opening.preflight)
        }
        let data = try ShowSnapshot.encode(ShowState(show: Show(queue: queue)), savedAt: savedAt)
        #expect(try ShowSnapshot.decode(data).state.show.queue == queue)
        return data.count
    }
    let (none, hundred, thousand) = (try size(items: 0), try size(items: 100), try size(items: 1000))
    #expect(hundred < 50_000)
    // Every item costs the same, give or take the comma the first one does not need.
    #expect(abs((thousand - none) - 10 * (hundred - none)) <= 10)
}

// MARK: - The store

private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "PresenterCoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer {
        // A case may have taken write access away; without it the directory cannot be removed.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) }
    }
    try body(directory)
}

/// Loads a file that cannot be read and returns where it went: beside it, under a name of its own.
private func movedAside(_ store: ShowStateStore, now: Date, _ error: ShowSnapshotError) throws -> URL {
    guard case .unreadable(error, movedTo: let url?) = store.load(now: now) else {
        throw CocoaError(.fileReadUnknown)
    }
    #expect(url.deletingLastPathComponent().path == store.fileURL.deletingLastPathComponent().path)
    #expect(url.lastPathComponent.hasPrefix("show.json.unreadable-\(Int(now.timeIntervalSince1970))-"))
    return url
}

private func names(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
}

enum StoreCase: String, CaseIterable, Sendable {
    case nothingSaved, saveAndLoad, secondSaveReplaces, replacesWholeFile, corruptFileMovedAside, newerFileMovedAside,
         unreadableBytes, directoryAtPath, twoInOneSecond, impossibleToken, unwritableFolder, missingFolder
}

@Test(arguments: StoreCase.allCases)
func store(testCase: StoreCase) throws {
    try withTemporaryDirectory { directory in
        let file = directory.appending(path: "show.json")
        let store = ShowStateStore(fileURL: file)
        let now = Date(timeIntervalSince1970: 1_800_000_100.9)
        let restoredP = try ShowSnapshot.decode(ShowSnapshot.encode(Column.P.state, savedAt: savedAt))
        let junk = Data("{".utf8)

        switch testCase {
        case .nothingSaved:
            #expect(store.load(now: now) == .nothingSaved)
            #expect(try names(in: directory) == [])

        case .saveAndLoad:
            try store.save(Column.P.state, at: savedAt)
            #expect(try Data(contentsOf: file) == ShowSnapshot.encode(Column.P.state, savedAt: savedAt))
            #expect(store.load(now: now) == .restored(restoredP))
            #expect(store.load(now: now) == .restored(restoredP)) // loading leaves the file where it is
            #expect(try names(in: directory) == ["show.json"])

        case .secondSaveReplaces:
            try store.save(Column.L.state, at: savedAt)
            try store.save(Column.P.state, at: savedAt)
            #expect(store.load(now: now) == .restored(restoredP))
            #expect(try names(in: directory) == ["show.json"]) // no temporary file is left over

        case .replacesWholeFile:
            // Atomic: the new file takes the old one's place; the old bytes are never written over.
            try store.save(Column.L.state, at: savedAt)
            let old = directory.appending(path: "old")
            try FileManager.default.linkItem(at: file, to: old)
            try store.save(Column.P.state, at: savedAt)
            #expect(try Data(contentsOf: old) == ShowSnapshot.encode(Column.L.state, savedAt: savedAt))
            #expect(try Data(contentsOf: file) == ShowSnapshot.encode(Column.P.state, savedAt: savedAt))

        case .corruptFileMovedAside:
            try junk.write(to: file)
            let aside = try movedAside(store, now: now, .corrupt)
            #expect(try names(in: directory) == [aside.lastPathComponent])
            #expect(try Data(contentsOf: aside) == junk)
            #expect(store.load(now: now) == .nothingSaved)
            try store.save(Column.P.state, at: savedAt)
            #expect(try Data(contentsOf: aside) == junk)

        case .newerFileMovedAside:
            let newer = Data(#"{"version":2}"#.utf8)
            try newer.write(to: file)
            let aside = try movedAside(store, now: now, .newerVersion(2))
            #expect(try Data(contentsOf: aside) == newer)
            #expect(store.load(now: now) == .nothingSaved)

        case .unreadableBytes:
            try store.save(Column.P.state, at: savedAt)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            let aside = try movedAside(store, now: now, .corrupt)
            #expect(try names(in: directory) == [aside.lastPathComponent])

        case .directoryAtPath:
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try store.save(Column.P.state, at: savedAt) }
            _ = try movedAside(store, now: now, .corrupt)
            #expect(store.load(now: now) == .nothingSaved)

        case .twoInOneSecond:
            // Both files are kept, and a save after them touches neither.
            let earlier = Data("earlier".utf8)
            try earlier.write(to: file)
            let first = try movedAside(store, now: now, .corrupt)
            try junk.write(to: file)
            let second = try movedAside(store, now: now, .corrupt)
            try store.save(Column.P.state, at: savedAt)
            #expect(try Data(contentsOf: first) == earlier)
            #expect(try Data(contentsOf: second) == junk)

        case .impossibleToken:
            // Restored, it would end the app at the next start, and again after every relaunch.
            var saved = Column.P.state
            saved.lastToken = .max
            try store.save(saved, at: savedAt)
            _ = try movedAside(store, now: now, .corrupt)
            #expect(store.load(now: now) == .nothingSaved)

        case .unwritableFolder:
            try junk.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            #expect(store.load(now: now) == .unreadable(.corrupt, movedTo: nil))
            #expect(throws: (any Error).self) { try store.save(Column.P.state, at: savedAt) }
            #expect(try Data(contentsOf: file) == junk)

        case .missingFolder:
            let lost = ShowStateStore(fileURL: directory.appending(path: "missing/show.json"))
            #expect(throws: (any Error).self) { try lost.save(Column.P.state, at: savedAt) }
            #expect(lost.load(now: now) == .nothingSaved)
            #expect(try names(in: directory) == [])
        }
    }
}
