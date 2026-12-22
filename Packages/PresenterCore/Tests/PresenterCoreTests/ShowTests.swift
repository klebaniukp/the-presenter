import Foundation
import Testing
@testable import PresenterCore

@Test(arguments: [
    ("nil gives A", Show.fixture, nil, Item.A.id),
    ("A gives B", Show.fixture, Item.A.id, Item.B.id),
    ("C gives nil", Show.fixture, Item.C.id, nil),
    ("unknown gives A", Show.fixture, ItemID(), Item.A.id),
    ("empty queue gives nil", Show(), nil, nil),
] as [(String, Show, ItemID?, ItemID?)])
func itemAfterAnchor(name: String, show: Show, anchor: ItemID?, expected: ItemID?) {
    #expect(show.item(after: anchor)?.id == expected, "\(name)")
}

@Test(arguments: [
    ("item override", EndOfDeckPolicy.hold, EndOfDeckPolicy.hold),
    ("default", nil, EndOfDeckPolicy.black),
] as [(String, EndOfDeckPolicy?, EndOfDeckPolicy)])
func endPolicy(name: String, override: EndOfDeckPolicy?, expected: EndOfDeckPolicy) {
    var item = Item.A
    item.endPolicy = override
    let show = Show(settings: ShowSettings(defaultEndPolicy: .black))
    #expect(show.endPolicy(for: item) == expected, "\(name)")
}

/// A different item that reuses A's id.
private let duplicateA = Item(id: Item.A.id, title: "second", kind: Item.B.kind, source: Item.B.source,
                              libraryPath: Item.B.libraryPath)

private func show(guardSeconds: Double? = 3, timeout: Double = 10) -> Show {
    Show(settings: ShowSettings(endGuardSeconds: guardSeconds, transitionTimeoutSeconds: timeout))
}

@Test(arguments: [
    ("duplicate id keeps the first", Show(queue: [.A, .B, duplicateA]), Show(queue: [.A, .B])),
    ("guard 0 becomes nil", show(guardSeconds: 0), show(guardSeconds: nil)),
    ("guard -1 becomes nil", show(guardSeconds: -1), show(guardSeconds: nil)),
    ("guard infinity becomes nil", show(guardSeconds: .infinity), show(guardSeconds: nil)),
    ("timeout 0 becomes 10", show(timeout: 0), show(timeout: 10)),
    ("timeout NaN becomes 10", show(timeout: .nan), show(timeout: 10)),
    ("guard above 60 becomes 60", show(guardSeconds: 60.5), show(guardSeconds: 60)),
    ("guard 1e-300 becomes 0.1", show(guardSeconds: 1e-300), show(guardSeconds: 0.1)),
    ("guard 0.1 stays", show(guardSeconds: 0.1), show(guardSeconds: 0.1)),
    ("timeout 1e-300 becomes 1", show(timeout: 1e-300), show(timeout: 1)),
    ("timeout just below 1 becomes 1", show(timeout: 0.99), show(timeout: 1)),
    ("timeout 1 stays", show(timeout: 1), show(timeout: 1)),
    ("guard 60 stays", show(guardSeconds: 60), show(guardSeconds: 60)),
    ("timeout above 300 becomes 300", show(timeout: 1e300), show(timeout: 300)),
    ("timeout 300 stays", show(timeout: 300), show(timeout: 300)),
    ("timeout infinity becomes 10", show(timeout: .infinity), show(timeout: 10)),
    ("valid show unchanged", Show.fixture, Show.fixture),
])
func normalized(name: String, input: Show, expected: Show) {
    #expect(input.normalized() == expected, "\(name)")
}

private let fullShow: Show = {
    var show = Show.fixture
    show.queue[0].endPolicy = .hold
    show.queue[0].source.checksum = "abc123"
    show.queue[0].preflight = PreflightResult(status: .amber, issues: ["missing font"])
    show.settings = ShowSettings(defaultEndPolicy: .fallback, endGuardSeconds: nil, transitionTimeoutSeconds: 5)
    return show
}()

@Test(arguments: [("full show", fullShow), ("empty show", Show())])
func codableRoundTrip(name: String, show: Show) throws {
    let data = try JSONEncoder().encode(show)
    #expect(try JSONDecoder().decode(Show.self, from: data) == show, "\(name)")
}

@Test func itemIDEncodesAsPlainString() throws {
    let id = ItemID()
    let data = try JSONEncoder().encode(id)
    #expect(String(decoding: data, as: UTF8.self) == "\"\(id.rawValue.uuidString)\"")
}
