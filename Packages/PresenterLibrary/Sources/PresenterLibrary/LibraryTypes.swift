import CoreGraphics
import Foundation
import PresenterCore

/// An entry of the library. Not an `ItemID`: one entry may be on the stage as several items.
public struct LibraryID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(UUID.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum IssueSeverity: String, Codable, Sendable { case note, amber, red }

public struct PreflightIssue: Codable, Equatable, Sendable {
    public var id: String // from the catalogue, e.g. "pptx.font-missing"
    public var severity: IssueSeverity
    public var text: String // finished English sentence for the operator, without the slide numbers
    public var slides: [Int] // 1-based; empty: the whole file

    /// The text as the badge shows it, with the first slide numbers after it.
    fileprivate var line: String {
        guard !slides.isEmpty else { return text }
        let shown = 10
        let sorted = slides.sorted()
        let named = sorted.prefix(shown).map(String.init).joined(separator: ", ")
        let more = sorted.count > shown ? " and \(sorted.count - shown) more" : ""
        return "\(text) (\(sorted.count == 1 ? "slide" : "slides") \(named)\(more))"
    }
}

public struct PreflightReport: Codable, Equatable, Sendable {
    public var issues: [PreflightIssue]
    public var isComplete: Bool // false: not checked yet, or only partly checkable (Keynote)

    /// The badge: any red issue gives red, else any amber gives amber, else green if the check is complete, else
    /// unchecked. Notes never change the colour. The texts are ordered red, amber, note.
    public var result: PreflightResult {
        let red = issues.filter { $0.severity == .red }
        let amber = issues.filter { $0.severity == .amber }
        let notes = issues.filter { $0.severity == .note }
        let status: PreflightStatus = if !red.isEmpty {
            .red
        } else if !amber.isEmpty {
            .amber
        } else if isComplete {
            .green
        } else {
            .unchecked
        }
        return PreflightResult(status: status, issues: (red + amber + notes).map(\.line))
    }
}

public struct LibraryEntry: Identifiable, Equatable, Sendable {
    public enum Processing: Equatable, Sendable { case waiting, running(Double), done, interrupted }

    public let id: LibraryID
    public var title: String
    public let kind: ItemKind
    public let source: SourceFile
    public let libraryPath: String // relative to the library root
    public var safeMode: SafeModeAssets?
    public var pdfNotes: PDFNotesPlacement?
    public var report: PreflightReport
    public var processing: Processing
    public var slideCount: Int?
    public var thumbnailCount: Int
    public let byteCount: Int64
    public let importedAt: Date

    /// A new item of the show, with a new `ItemID` each time: the same entry may be the loop and also be queued.
    public func makeItem() -> Item {
        Item(title: title, kind: kind, source: source, libraryPath: libraryPath, safeMode: safeMode,
             preflight: report.result, pdfNotes: pdfNotes)
    }

    /// `item` with what the library has learnt since: safe mode, badge and notes side. Nil if it is of another entry.
    public func refresh(_ item: Item) -> Item? {
        guard item.libraryPath == libraryPath else { return nil }
        var item = item
        item.safeMode = safeMode
        item.preflight = report.result
        item.pdfNotes = pdfNotes
        return item
    }
}

public enum ImportOutcome: Equatable, Sendable { case added(LibraryEntry), duplicate(LibraryEntry) }

public enum ImportError: Error, Equatable, Sendable {
    case isLink, unsupportedType(advice: String?), nothingToImport, insideLibrary, tooLarge(limit: Int64), tooManyFiles
    case notEnoughSpace(needed: Int64), sourceMissing, sourceUnreadable, sourceStalled, changedWhileCopying
    case libraryNotWritable, cancelled

    /// For the operator. Never holds a path.
    public var reason: String {
        switch self {
        case .isLink: "This is a link or an alias, not the file itself. Choose the original."
        case .unsupportedType(let advice):
            ["This type of file cannot be imported.", advice].compactMap(\.self).joined(separator: " ")
        case .nothingToImport: "There is nothing here that can be imported."
        case .insideLibrary: "This file is already inside the library."
        case .tooLarge(let limit): "This is larger than the limit of \(Self.gigabytes(limit))."
        case .tooManyFiles: "This folder holds too many files or folders."
        case .notEnoughSpace(let needed): "There is not enough free space: \(Self.gigabytes(needed)) is needed."
        case .sourceMissing: "The file is no longer there. Was the stick removed?"
        case .sourceUnreadable: "The file could not be read."
        case .sourceStalled: "Reading the file stopped for too long. Check the stick and try again."
        case .changedWhileCopying: "The file changed while it was being copied. Try again."
        case .libraryNotWritable: "The library cannot be written to."
        case .cancelled: "The import was cancelled."
        }
    }

    /// Rounded up to a tenth, so that a needed size is never shown too small.
    private static func gigabytes(_ bytes: Int64) -> String {
        let tenth: Int64 = 100_000_000
        let tenths = bytes / tenth + (bytes % tenth > 0 ? 1 : 0)
        return tenths % 10 == 0 ? "\(tenths / 10) GB" : "\(tenths / 10).\(tenths % 10) GB"
    }
}

public enum LibraryError: Error, Equatable, Sendable { case inUse, notWritable, newerVersion(Int), damaged, unknownEntry }

public enum LibraryChange: Equatable, Sendable { case changed(LibraryEntry), removed(LibraryID) }

public struct PPTXOutline: Equatable, Sendable {
    public struct Video: Equatable, Sendable {
        public var part: String? // embedded part; nil if linked
        public var rect: CGRect? // fractions of the slide, origin top left (as in the manifest); nil: unknown
        public var isRotated: Bool
    }

    public struct Slide: Equatable, Sendable {
        public var isHidden: Bool
        public var videos: [Video]
    }

    public var slides: [Slide] // in show order
}

// MARK: Processing, between the library and the checks

struct ProcessingJob: Sendable { let kind: ItemKind; let content: URL; let work: URL; let pdfNotes: PDFNotesPlacement?; let progress: @Sendable (Double) -> Void }

struct ProcessingOutcome: Sendable {
    var report: PreflightReport
    var slideCount: Int?
    var safe: SafePlacement
    var safeSlideCount: Int
    var thumbnailCount: Int
}

/// Where the safe-mode copy of an entry is.
enum SafePlacement: String, Codable, Sendable { case none, content, folder }

protocol EntryProcessing: Sendable {
    func process(_ job: ProcessingJob) async throws(CancellationError) -> ProcessingOutcome
}
