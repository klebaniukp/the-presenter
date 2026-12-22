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

    /// Opens no file; it only follows links, to see that the path stays in the library.
    public func makePlayer(for item: Item, mode: PlaybackMode) -> (any Player)? {
        switch mode {
        case .safeMode:
            guard let folder = item.safeMode.flatMap({ inLibrary($0.directory) }) else { return nil }
            return PagedPlayer.safeMode(url: folder, outputSize: outputPixelSize)
        case .primary:
            switch item.kind {
            case .pdf:
                return inLibrary(item.libraryPath).map { PagedPlayer.pdf(url: $0, outputSize: outputPixelSize, notes: item.pdfNotes) }
            case .images:
                return inLibrary(item.libraryPath).map { PagedPlayer.images(url: $0, outputSize: outputPixelSize) }
            case .video:
                return inLibrary(item.libraryPath).map { VideoPlayer(url: $0) }
            case .powerpoint, .keynote, .html:
                return nil // the engines come with M5 and M6, the web player in Phase 2
            }
        }
    }

    /// The file or folder at `path`, links followed. Nil if the path is absolute, has "..", or leads out of the
    /// library through a link. A file that is not there is let through: its player reports it.
    private func inLibrary(_ path: String) -> URL? {
        let components = path.split(separator: "/").map(String.init)
        guard !path.hasPrefix("/"), !components.contains("..") else { return refuse() }
        let root = libraryRoot.resolvingSymlinksInPath()
        var file = root
        // One step at a time: resolving the whole path leaves a link alone when what comes after it is missing.
        for component in components {
            file = file.appendingPathComponent(component).resolvingSymlinksInPath()
            // A link that is still there leads nowhere yet, and could lead anywhere later.
            guard file.path == root.path || file.path.hasPrefix(root.path + "/"),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { return refuse() }
        }
        return file.path == root.path ? refuse() : file
    }

    private func refuse() -> URL? {
        PlayerLog.logger.error("item refused: its path is not inside the library")
        return nil
    }
}
