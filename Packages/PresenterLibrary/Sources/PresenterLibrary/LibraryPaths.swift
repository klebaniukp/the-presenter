import Foundation

/// Where things are in a library. Stored paths are relative to the root, and none holds a name from the source.
struct LibraryPaths: Sendable {
    static let manifestName = "library.json"
    static let lockName = "library.lock"
    static let stagingName = "staging"
    static let itemsName = "items"
    static let recordName = "item.json"
    static let safeName = "safe"
    static let thumbnailsName = "thumbs"

    let root: URL

    var manifestFile: URL { root.appendingPathComponent(Self.manifestName, isDirectory: false) }
    var lockFile: URL { root.appendingPathComponent(Self.lockName, isDirectory: false) }
    var stagingFolder: URL { root.appendingPathComponent(Self.stagingName, isDirectory: true) }
    var itemsFolder: URL { root.appendingPathComponent(Self.itemsName, isDirectory: true) }

    func itemFolder(_ id: LibraryID) -> URL {
        itemsFolder.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
    }

    /// "items/<UUID>"
    static func itemPath(_ id: LibraryID) -> String { "\(itemsName)/\(id.rawValue.uuidString)" }

    /// The name of the copy inside its item folder: "deck-<first 8 of the id>", with the extension in lower case.
    /// An extension that is not plain ASCII letters and digits is left out, as is a missing one (an image folder).
    static func deckName(_ id: LibraryID, fileExtension: String?) -> String {
        let name = "deck-\(id.rawValue.uuidString.prefix(8))"
        guard let fileExtension, !fileExtension.isEmpty,
              fileExtension.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) })
        else { return name }
        return "\(name).\(fileExtension.lowercased())"
    }

    static func assetsName(generation: Int) -> String { "assets-\(generation)" }

    /// The file of slide `slide`, 1-based, among the copied images, the safe-mode pictures and the thumbnails.
    static func slideName(_ slide: Int, fileExtension: String = "jpg") -> String {
        String(format: "%04ld", slide) + "." + fileExtension
    }

    /// Whether `path` is relative and cannot leave the folder it counts from: no part of it is empty, "." or "..".
    /// Looks at bytes, as the file system does: a "/" followed by a combining mark is one `Character`, not a "/".
    static func isInside(_ path: String) -> Bool {
        !path.utf8.contains(0) && path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }
    }
}

/// The title the operator sees. It never becomes part of a path.
package enum LibraryTitle {
    static let untitled = "Untitled"

    /// The name of the source without its extension, cleaned. A folder of images keeps its whole name: a dot in it
    /// does not start an extension.
    static func of(_ source: URL, isImageFolder: Bool = false) -> String {
        cleaned((isImageFolder ? source : source.deletingPathExtension()).lastPathComponent)
    }

    /// Without control and bidirectional-override characters, in NFC, without space at the ends, at most
    /// `limit` characters; "Untitled" if nothing is left.
    package static func cleaned(_ title: String, limit: Int = LibraryLimits().titleCharacters) -> String {
        let normal = visible(title).precomposedStringWithCanonicalMapping
        let short = normal.trimmingCharacters(in: .whitespaces).prefix(limit)
        let result = String(short).trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? untitled : result
    }

    /// Without control and bidirectional-override characters, so that printing it does only what it shows.
    package static func visible(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.lazy.filter { !isRemoved($0) })
        return String(scalars)
    }

    private static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x202A...0x202E, 0x2066...0x2069: true // bidirectional embeddings, overrides and isolates
        case 0x2028, 0x2029: true // line and paragraph separators
        default: scalar.properties.generalCategory == .control
        }
    }
}
