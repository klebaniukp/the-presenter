import Foundation

/// `manifest.json` of a safe-mode folder. The library (M7) writes it and owns the format; S6 may still add to it.
///
/// The order of `slides` is the order of the deck. A file name is a path inside the folder.
public struct SafeModeManifest: Codable, Equatable, Sendable {
    public struct Overlay: Codable, Equatable, Sendable {
        public var video: String
        /// The video's rectangle as fractions of the slide image, origin top left.
        public var x, y, width, height: Double
        /// Nil: plays once and holds its last frame.
        public var loops: Bool?

        public init(video: String, x: Double, y: Double, width: Double, height: Double, loops: Bool? = nil) {
            self.video = video
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.loops = loops
        }
    }

    public struct Slide: Codable, Equatable, Sendable {
        public var image: String
        public var notes: String?
        public var overlays: [Overlay]?

        public init(image: String, notes: String? = nil, overlays: [Overlay]? = nil) {
            self.image = image
            self.notes = notes
            self.overlays = overlays
        }
    }

    public static let fileName = "manifest.json"
    public static let version = 1

    public var version: Int
    public var slides: [Slide]

    public init(version: Int = SafeModeManifest.version, slides: [Slide]) {
        self.version = version
        self.slides = slides
    }

    /// Nil, so that the folder order is played instead: there is no manifest, it is damaged or has no slide,
    /// or its version is not the one known here.
    public static func read(in folder: URL) -> SafeModeManifest? {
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
    public static func file(_ path: String, in folder: URL) -> URL? {
        // By bytes: to `String.split` a "prepend" character and the "/" after it are one `Character` and no "/".
        let slash = UInt8(ascii: "/")
        guard path.utf8.first != slash,
              !path.utf8.split(separator: slash).contains(where: { $0.elementsEqual("..".utf8) }) else { return nil }
        let folder = folder.resolvingSymlinksInPath()
        let file = folder.appendingPathComponent(path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }
}
