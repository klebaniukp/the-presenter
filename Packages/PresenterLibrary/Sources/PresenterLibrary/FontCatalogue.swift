import CoreText
import Foundation
import os

/// The fonts a deck can count on: those macOS has, those in `folders` and those Office has downloaded for this user
/// into the cloud-font cache under `library`. Files are only read and never registered. A folder that is not there,
/// or cannot be read, brings nothing.
///
/// A font is known by its family name or its display name ("Helvetica Neue Light" is found only by the second),
/// whatever the case. Only the names CoreText gives are known, not every language a font file holds. Everything is
/// read once, at the first question, which blocks: ask off the main thread.
///
/// macOS does not list all of its own fonts (Courier and Times are missing), so its font folder is read too.
/// CoreText's call that matches one name would find those, but it is not used: for a font that macOS only offers as
/// a download it did not return (seen with "Osaka"), and a name from a deck must not start a download.
final class FontCatalogue: Sendable {
    /// What PowerPoint brings: Calibri and Aptos are there, and macOS does not know them.
    static let powerPointFolder = URL(
        fileURLWithPath: "/Applications/Microsoft PowerPoint.app/Contents/Resources/DFonts", isDirectory: true)
    private static let systemFolder = URL(fileURLWithPath: "/System/Library/Fonts", isDirectory: true)
    /// For the app: one reading in a run. Tests give their own folders and never ask this one.
    static let shared = FontCatalogue(
        folders: [powerPointFolder],
        library: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first)

    private let folders: [URL]
    private let library: URL?
    private let limits: LibraryLimits
    private let names = OSAllocatedUnfairLock<Set<String>?>(initialState: nil)

    init(folders: [URL], library: URL? = nil, limits: LibraryLimits = LibraryLimits()) {
        self.folders = folders
        self.library = library
        self.limits = limits
    }

    func has(_ name: String) -> Bool {
        let key = Self.key(name)
        return names.withLock { [folders, library, limits] names in
            let known = names ?? Self.read(folders, library, limits)
            names = known
            return known.contains(key)
        }
    }

    /// Equal for two names that differ only in case.
    static func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    /// The family folders of the cloud fonts in a user's `Library`, one for each family and cache version. No link is
    /// followed below `library`, and not more than `folderFiles` entries of a folder are looked at.
    static func cloudFontFolders(in library: URL, limits: LibraryLimits = LibraryLimits()) -> [URL] {
        var cache = library
        for name in ["Group Containers", "UBF8T346G9.Office", "FontCache"] {
            cache.appendPathComponent(name, isDirectory: false) // with a trailing slash a link would be followed
            guard isKind(S_IFDIR, cache) else { return [] }
        }
        var found: [URL] = []
        for version in entries(of: cache, limits) where version.lastPathComponent.allSatisfy(\.isNumber) {
            let cloud = version.appendingPathComponent("CloudFonts", isDirectory: false)
            guard isKind(S_IFDIR, version), isKind(S_IFDIR, cloud) else { continue }
            found += entries(of: cloud, limits).filter { isKind(S_IFDIR, $0) }
        }
        return found
    }

    /// The files of the cloud fonts: at most `folderFiles` of them, none larger than one image may be.
    static func cloudFontFiles(in library: URL, limits: LibraryLimits = LibraryLimits()) -> [URL] {
        var found: [URL] = []
        for family in cloudFontFolders(in: library, limits: limits) {
            for file in entries(of: family, limits) {
                guard found.count < limits.folderFiles else { return found }
                if isKind(S_IFREG, file, atMost: limits.imageBytes) { found.append(file) }
            }
        }
        return found
    }

    private static func entries(of folder: URL, _ limits: LibraryLimits) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.prefix(limits.folderFiles).map { folder.appendingPathComponent($0, isDirectory: false) }
    }

    /// Of the item itself: a link is neither a folder nor a file.
    private static func isKind(_ kind: mode_t, _ url: URL, atMost bytes: Int64 = .max) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == kind && info.st_size <= bytes
    }

    private static func read(_ folders: [URL], _ library: URL?, _ limits: LibraryLimits) -> Set<String> {
        let installed = CTFontCollectionCreateFromAvailableFonts(nil)
        var descriptors = CTFontCollectionCreateMatchingFontDescriptors(installed) as? [CTFontDescriptor] ?? []
        var files = library.map { cloudFontFiles(in: $0, limits: limits) } ?? []
        for folder in [systemFolder] + folders {
            files += (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        for file in files {
            descriptors += CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
        }
        var names: Set<String> = []
        for descriptor in descriptors {
            for attribute in [kCTFontFamilyNameAttribute, kCTFontDisplayNameAttribute] {
                guard let name = CTFontDescriptorCopyAttribute(descriptor, attribute) as? String else { continue }
                names.insert(key(name))
            }
        }
        return names
    }
}
