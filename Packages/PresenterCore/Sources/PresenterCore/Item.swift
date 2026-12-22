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
    public var pdfNotes: PDFNotesPlacement? // nil: the pages carry no notes beside the slide
    public init(id: ItemID = ItemID(), title: String, kind: ItemKind, source: SourceFile, libraryPath: String,
                safeMode: SafeModeAssets? = nil, preflight: PreflightResult = .init(), endPolicy: EndOfDeckPolicy? = nil,
                pdfNotes: PDFNotesPlacement? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.source = source; self.libraryPath = libraryPath
        self.safeMode = safeMode; self.preflight = preflight; self.endPolicy = endPolicy
        self.pdfNotes = pdfNotes
    }
}

/// What a player is made from. Items with equal values give players that show the same.
public struct PlayerInputs: Codable, Equatable, Sendable {
    public var path: String // relative to the library root
    public var kind: ItemKind? // nil in safe mode
    public var pdfNotes: PDFNotesPlacement? // nil unless a PDF
}

public extension Item {
    /// Everything a `PlayerFactory` may read of an item. Nil: nothing can be made (safe mode without assets).
    func playerInputs(for mode: PlaybackMode) -> PlayerInputs? {
        switch mode {
        case .primary: PlayerInputs(path: libraryPath, kind: kind, pdfNotes: kind == .pdf ? pdfNotes : nil)
        case .safeMode: safeMode.map { PlayerInputs(path: $0.directory) }
        }
    }
}
