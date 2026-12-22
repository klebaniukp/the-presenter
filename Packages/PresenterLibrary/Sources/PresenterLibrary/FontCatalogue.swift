import CoreText
import Foundation
import os

/// The fonts a deck can count on: those macOS has and those in `folders`, which are only read and never registered.
/// A folder that is not there brings nothing.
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
    /// For the app: one reading in a run.
    static let shared = FontCatalogue(folders: [powerPointFolder])

    private let folders: [URL]
    private let names = OSAllocatedUnfairLock<Set<String>?>(initialState: nil)

    init(folders: [URL]) { self.folders = folders }

    func has(_ name: String) -> Bool {
        let key = Self.key(name)
        return names.withLock { [folders] names in
            let known = names ?? Self.read(folders)
            names = known
            return known.contains(key)
        }
    }

    /// Equal for two names that differ only in case.
    static func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    private static func read(_ folders: [URL]) -> Set<String> {
        let installed = CTFontCollectionCreateFromAvailableFonts(nil)
        var descriptors = CTFontCollectionCreateMatchingFontDescriptors(installed) as? [CTFontDescriptor] ?? []
        for folder in [systemFolder] + folders {
            let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for file in files ?? [] {
                descriptors += CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
            }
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
