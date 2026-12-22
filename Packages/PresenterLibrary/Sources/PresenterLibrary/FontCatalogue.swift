import CoreText
import Foundation
import os

/// Where a font comes from, in the order in which they are listed.
package enum FontSource: Int, CaseIterable, Sendable {
    case system // of macOS
    case computer // /Library/Fonts: installed for all users
    case user // installed for this user
    case powerPoint // inside PowerPoint: macOS does not know it
    case other // somewhere else, or CoreText names no file
}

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
///
/// A name keeps every place that it was found in, told by the path of the font's file. The given `folders` count as
/// PowerPoint's, unless they lie in one of the other places.
package final class FontCatalogue: Sendable {
    /// What PowerPoint brings: Calibri and Aptos are there, and macOS does not know them.
    package static let powerPointFolder = URL(
        fileURLWithPath: "/Applications/Microsoft PowerPoint.app/Contents/Resources/DFonts", isDirectory: true)
    private static let systemFolder = URL(fileURLWithPath: "/System/Library/Fonts", isDirectory: true)
    /// Of the account, not of `$HOME`.
    package static let userFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Fonts", isDirectory: true)
    /// For the app: one reading in a run.
    static let shared = FontCatalogue(folders: [powerPointFolder])

    private let folders: [URL]
    private let readsInstalled: Bool
    /// The folder of each source, resolved and ending in "/". The first that a file lies in is its source.
    private let places: [(path: String, source: FontSource)]
    private let names = OSAllocatedUnfairLock<[String: Set<FontSource>]?>(initialState: nil)

    /// `userFonts` only says which files are the user's: what is installed there, CoreText lists. With
    /// `readsInstalled` false only `folders` are read, neither CoreText's list nor the system's folder.
    package init(folders: [URL], userFonts: URL = FontCatalogue.userFolder, readsInstalled: Bool = true) {
        self.folders = folders
        self.readsInstalled = readsInstalled
        let known: [(URL, FontSource)] = [
            (userFonts, .user), (URL(fileURLWithPath: "/Library/Fonts", isDirectory: true), .computer),
            (URL(fileURLWithPath: "/System", isDirectory: true), .system),
        ] + folders.map { ($0, .powerPoint) }
        places = known.map { (Self.resolved($0.0) + "/", $0.1) }
    }

    func has(_ name: String) -> Bool { !sources(of: name).isEmpty }

    /// Where the font is found; empty if it is missing.
    package func sources(of name: String) -> Set<FontSource> {
        let key = Self.key(name)
        return names.withLock { names in
            let known = names ?? read()
            names = known
            return known[key] ?? []
        }
    }

    /// Equal for two names that differ only in case.
    package static func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    /// The source of the font in `file`, with symbolic links followed.
    func source(of file: URL?) -> FontSource {
        guard let file else { return .other }
        let path = Self.resolved(file)
        // By bytes: to `String.hasPrefix` a file name that begins with a combining mark takes the "/" before it along.
        return places.first { path.utf8.starts(with: $0.path.utf8) }?.source ?? .other
    }

    /// In one Unicode form, so that paths can be compared by their bytes.
    private static func resolved(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }

    private func read() -> [String: Set<FontSource>] {
        var descriptors: [CTFontDescriptor] = []
        if readsInstalled {
            let installed = CTFontCollectionCreateFromAvailableFonts(nil)
            descriptors = CTFontCollectionCreateMatchingFontDescriptors(installed) as? [CTFontDescriptor] ?? []
        }
        for folder in (readsInstalled ? [Self.systemFolder] : []) + folders {
            let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for file in files ?? [] {
                descriptors += CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
            }
        }
        var names: [String: Set<FontSource>] = [:]
        var sourceOfFile: [URL: FontSource] = [:] // a file holds many faces
        for descriptor in descriptors {
            let file = CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL
            let source = file.flatMap { sourceOfFile[$0] } ?? source(of: file)
            if let file { sourceOfFile[file] = source }
            for attribute in [kCTFontFamilyNameAttribute, kCTFontDisplayNameAttribute] {
                guard let name = CTFontDescriptorCopyAttribute(descriptor, attribute) as? String else { continue }
                names[Self.key(name), default: []].insert(source)
            }
            for name in Self.namesInEveryLanguage(of: descriptor) { names[Self.key(name), default: []].insert(source) }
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
