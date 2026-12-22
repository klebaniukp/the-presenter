import CoreText
import Foundation
import os

/// The fonts a deck can count on: those macOS has and those in `folders`, which are only read and never registered.
/// A folder that is not there brings nothing.
///
/// A font is known by its family name or its display name ("Helvetica Neue Light" is found only by the second),
/// whatever the case. A Japanese, Chinese or Korean font is often named in its own language in a deck, and CoreText
/// gives the English name only, so the names in every language of each font's `name` table are known too. Everything
/// is read once, at the first question, which blocks: ask off the main thread.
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
            for name in namesInEveryLanguage(of: descriptor) { names.insert(key(name)) }
        }
        return names
    }

    /// The family and full names (ids 1, 4 and 16) of one face, in every language of its `name` table. A table that
    /// ends early gives the names read so far; a name that lies outside it is left out.
    private static func namesInEveryLanguage(of descriptor: CTFontDescriptor) -> [String] {
        let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
        guard let data = CTFontCopyTable(font, CTFontTableTag(kCTFontTableName), []) as Data? else { return [] }
        let table = [UInt8](data)
        func number(at offset: Int) -> Int? {
            offset + 1 < table.count ? Int(table[offset]) << 8 | Int(table[offset + 1]) : nil
        }
        guard let count = number(at: 2), let text = number(at: 4) else { return [] }
        var found: [String] = []
        for record in (0..<count).map({ 6 + 12 * $0 }) {
            guard let platform = number(at: record), let script = number(at: record + 2),
                  let id = number(at: record + 6), let length = number(at: record + 8),
                  let offset = number(at: record + 10) else { break }
            guard [1, 4, 16].contains(id), text + offset + length <= table.count,
                  let encoding = encoding(platform: platform, script: script),
                  let name = String(bytes: table[text + offset..<text + offset + length], encoding: encoding)
            else { continue }
            found.append(name)
        }
        return found
    }

    /// How a name is written: as UTF-16 for the Unicode and Windows platforms, and for the Macintosh one in the Mac
    /// encoding of its script, which CoreFoundation numbers the same way.
    private static func encoding(platform: Int, script: Int) -> String.Encoding? {
        switch platform {
        case 0, 3:
            return .utf16BigEndian
        case 1:
            let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(script))
            return encoding == UInt(kCFStringEncodingInvalidId) ? nil : String.Encoding(rawValue: encoding)
        default:
            return nil
        }
    }
}
