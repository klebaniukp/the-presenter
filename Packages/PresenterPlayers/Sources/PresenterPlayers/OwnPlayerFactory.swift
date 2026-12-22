import Foundation
import PresenterCore

/// The players of this package, for items in the library at `libraryRoot`. PowerPoint, Keynote and HTML have
/// none yet, so the show falls back to their safe-mode copy.
@MainActor public final class OwnPlayerFactory: PlayerFactory {
    public let libraryRoot: URL
    /// For players made from now on; one already made is told with `setOutputPixelSize`.
    public var outputPixelSize: CGSize

    public init(libraryRoot: URL, outputPixelSize: CGSize) {
        self.libraryRoot = libraryRoot
        self.outputPixelSize = outputPixelSize
    }

    /// No file is opened or read. The links on the path are followed, to see that it stays in the library.
    public func makePlayer(for item: Item, mode: PlaybackMode) throws(PlayerError) -> any Player {
        switch mode {
        case .safeMode:
            guard let safeMode = item.safeMode else { throw .fileMissing }
            return PagedPlayer.safeMode(url: try inLibrary(safeMode.directory), outputSize: outputPixelSize)
        case .primary:
            switch item.kind {
            case .pdf:
                return PagedPlayer.pdf(url: try inLibrary(item.libraryPath), outputSize: outputPixelSize, notes: item.pdfNotes)
            case .images:
                return PagedPlayer.images(url: try inLibrary(item.libraryPath), outputSize: outputPixelSize)
            case .video:
                return VideoPlayer(url: try inLibrary(item.libraryPath))
            case .powerpoint, .keynote, .html:
                throw .unsupported // the engines come with M5 and M6, the web player in Phase 2
            }
        }
    }

    /// The file or folder at `path`, links followed. Refused, as a missing file, if the path is absolute, has "..",
    /// or leads out of the library through a link. A file that is not there is let through: its player reports it.
    private func inLibrary(_ path: String) throws(PlayerError) -> URL {
        // By bytes: to `String.split` a "prepend" character and the "/" after it are one `Character` and no "/".
        let slash = UInt8(ascii: "/")
        let components = path.utf8.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
        guard path.utf8.first != slash, !components.contains("..") else { throw refusal() }
        let root = libraryRoot.resolvingSymlinksInPath()
        var file = root
        // One step at a time: resolving the whole path leaves a link alone when what comes after it is missing.
        for component in components {
            file = file.appendingPathComponent(component).resolvingSymlinksInPath()
            // A link that is still there leads nowhere yet, and could lead anywhere later.
            guard file.path == root.path || file.path.hasPrefix(root.path + "/"),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { throw refusal() }
        }
        guard file.path != root.path else { throw refusal() }
        return file
    }

    private func refusal() -> PlayerError {
        PlayerLog.logger.error("item refused: its path is not inside the library")
        return .fileMissing
    }
}
