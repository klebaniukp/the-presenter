@testable import PresenterCore

private func fixtureItem(_ title: String, _ kind: ItemKind) -> Item {
    Item(title: title, kind: kind, source: SourceFile(originalPath: "/decks/\(title)"), libraryPath: "items/\(title)",
         safeMode: SafeModeAssets(directory: "items/\(title)/safe", slideCount: 10))
}

extension Item {
    static let L = fixtureItem("L", .video)
    static let S = fixtureItem("S", .images)
    static let A = fixtureItem("A", .powerpoint)
    static let B = fixtureItem("B", .keynote)
    static let C = fixtureItem("C", .pdf)
}

extension Show {
    /// Loop L, situational S (armed), queue A, B, C; default settings (next in queue, guard 3 s).
    static let fixture = Show(loop: .L, situational: .S, isSituationalArmed: true, queue: [.A, .B, .C])
}
