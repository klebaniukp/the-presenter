import Foundation

/// `manifest.json` of a safe-mode folder. Provisional until S6 and M7, which writes it and takes this type over.
///
/// The order of `slides` is the order of the deck. A file name is a path inside the folder.
struct SafeModeManifest: Decodable, Equatable, Sendable {
    struct Overlay: Decodable, Equatable, Sendable {
        var video: String
        /// The video's rectangle as fractions of the slide image, origin top left.
        var x, y, width, height: Double
        /// Nil: plays once and holds its last frame.
        var loops: Bool?
    }

    struct Slide: Decodable, Equatable, Sendable {
        var image: String
        var notes: String?
        var overlays: [Overlay]?
    }

    static let fileName = "manifest.json"
    static let version = 1

    var version: Int
    var slides: [Slide]

    /// Nil, so that the folder order is played instead: there is no manifest, it is damaged or has no slide,
    /// or its version is not the one known here.
    static func read(in folder: URL) -> SafeModeManifest? {
        guard let file = file(fileName, in: folder) else { return nil }
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONDecoder().decode(SafeModeManifest.self, from: data),
              manifest.version == version, !manifest.slides.isEmpty
        else {
            PlayerLog.logger.error("safe mode manifest ignored: damaged or of another version")
            return nil
        }
        return manifest
    }

    /// The file a manifest names. Nil if it is not there, or the name could lead out of the folder:
    /// an absolute path, "..", or a symbolic link that points outside.
    static func file(_ path: String, in folder: URL) -> URL? {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let folder = folder.resolvingSymlinksInPath()
        let file = folder.appendingPathComponent(path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }
}
