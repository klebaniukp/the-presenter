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

    func changed(_ change: (inout Item) -> Void) -> Item {
        var copy = self
        change(&copy)
        return copy
    }

    var moved: Item { changed { $0.libraryPath += "-2" } }
    var noted: Item { changed { $0.pdfNotes = .right } }
    var newSafe: Item { changed { $0.safeMode?.directory = "items/\(title)/2/safe" } }
    var noSafe: Item { changed { $0.safeMode = nil } }
    /// Everything changed that no player is made from.
    var cosmetic: Item {
        changed {
            $0.title = "renamed"
            $0.source.checksum = "new"
            $0.preflight = PreflightResult(status: .amber, issues: ["missing font"])
            $0.endPolicy = .hold
            $0.safeMode?.slideCount = 12
        }
    }

    func of(_ kind: ItemKind) -> Item { changed { $0.kind = kind } }
}

extension Show {
    /// Loop L, situational S (armed), queue A, B, C; default settings (next in queue, guard 3 s).
    static let fixture = Show(loop: .L, situational: .S, isSituationalArmed: true, queue: [.A, .B, .C])

    /// The same show with the item of that id replaced, wherever it is.
    func replacing(_ item: Item) -> Show {
        var copy = self
        copy.queue = queue.map { $0.id == item.id ? item : $0 }
        if loop?.id == item.id { copy.loop = item }
        if situational?.id == item.id { copy.situational = item }
        return copy
    }
}
