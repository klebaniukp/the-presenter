import Foundation
import PresenterLibrary

/// The arguments of `check`.
struct CheckOptions: Equatable {
    static let usage = "usage: presenter-fonts check [--list FILE] [--no-list] [--font NAME]... [--deck FILE.pptx]..."

    struct Wrong: Error, Equatable {
        let message: String
    }

    var list: String? // the last `--list`
    var usesList = true
    var fonts: [String] = []
    var decks: [String] = []

    init() {}

    init(parsing arguments: some Sequence<String>) throws(Wrong) {
        var rest = arguments.makeIterator()
        while let flag = rest.next() {
            if flag == "--no-list" {
                usesList = false
                continue
            }
            guard ["--list", "--font", "--deck"].contains(flag) else {
                let name = (flag as NSString).lastPathComponent // without a folder
                throw Wrong(message: "unknown argument \(LibraryTitle.cleaned(name))")
            }
            guard let value = rest.next(), !value.hasPrefix("--"),
                  !value.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw Wrong(message: "\(flag) needs a value")
            }
            switch flag {
            case "--list": list = value
            case "--font": fonts.append(value.trimmingCharacters(in: .whitespaces))
            default: decks.append(value)
            }
        }
    }
}

/// A list of font names: one a line, `#` starts a comment, blank lines are ignored. UTF-8.
enum FontList {
    static let defaultName = "show-fonts.txt"
    static let names = 1_000
    static let nameBytes = 200
    static let fileBytes = 1_000_000

    /// Nil: not UTF-8, a control character in a name (UTF-16 without a mark reads so), or above a limit.
    static func parse(_ data: Data) -> [String]? {
        guard data.count <= fileBytes, var text = String(data: data, encoding: .utf8) else { return nil }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        var found: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let name = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { continue }
            guard found.count < names, name.utf8.count <= nameBytes,
                  !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            else { return nil }
            found.append(name)
        }
        return found
    }

    /// Nil also for a file that cannot be read, or is no regular file (reading a pipe would wait for ever).
    static func read(_ file: URL) -> [String]? {
        let file = file.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        // An empty file gives nil and no error.
        do { return parse(try handle.read(upToCount: fileBytes + 1) ?? Data()) } catch { return nil }
    }
}

/// The fonts of one deck.
struct DeckFonts: Equatable {
    var file: String // the name of the file, without its folder
    var used: Set<String>
    var embedded: Set<String>
}

/// What `check` prints about the fonts, and how many are missing.
struct CheckReport: Equatable {
    var lines: [String]
    var missing: Int

    /// `names` come from the list and from `--font`: an embedded font does not serve them, nor another deck that
    /// does not hold it. Names that differ only in case are one, and placeholder names are dropped.
    init(names: [String], decks: [DeckFonts], sources: (String) -> Set<FontSource>) {
        struct Wanted {
            var name: String // as first seen
            var embeddedIn: [String] = []
            var isNeeded = false // by someone who does not bring it
        }
        var wanted: [String: Wanted] = [:]
        func add(_ name: String, embeddedIn deck: String?) {
            let key = FontCatalogue.key(name)
            guard !PPTXCheck.placeholderFonts.contains(key) else { return }
            var entry = wanted[key] ?? Wanted(name: name)
            if let deck {
                if entry.embeddedIn.last != deck { entry.embeddedIn.append(deck) }
            } else {
                entry.isNeeded = true
            }
            wanted[key] = entry
        }
        for name in names { add(name, embeddedIn: nil) }
        for deck in decks {
            let embedded = Set(deck.embedded.map(FontCatalogue.key))
            for name in deck.used.sorted() {
                add(name, embeddedIn: embedded.contains(FontCatalogue.key(name)) ? deck.file : nil)
            }
            for name in deck.embedded.sorted() { add(name, embeddedIn: deck.file) }
        }

        lines = []
        missing = 0
        for (_, entry) in wanted.sorted(by: { $0.key < $1.key }) {
            let name = LibraryTitle.cleaned(entry.name)
            let found = sources(entry.name).sorted { $0.rawValue < $1.rawValue }
            if !found.isEmpty {
                let places = found.map(Self.label).joined(separator: ", ")
                let note = found == [.powerPoint]
                    ? "  (PowerPoint only: Keynote and Presenter's own players do not see it)" : ""
                lines.append("present  \(name)  [\(places)]\(note)")
            } else if !entry.isNeeded {
                let files = entry.embeddedIn.map { LibraryTitle.cleaned($0) }.joined(separator: ", ")
                lines.append("embedded \(name)  [in \(files)]")
            } else {
                lines.append("MISSING  \(name)")
                missing += 1
            }
        }
        lines.append("\(missing) of \(wanted.count) missing")
    }

    private static func label(_ source: FontSource) -> String {
        switch source {
        case .system: "system"
        case .computer: "computer"
        case .user: "user"
        case .powerPoint: "powerpoint"
        case .other: "other"
        }
    }
}

/// `presenter-fonts check`. It only reads. No folder is printed, only names of files.
func runCheck(_ options: CheckOptions, _ context: SetupContext) -> Int32 {
    var names: [String] = []
    if options.usesList {
        let beside = context.executableDirectory?.appendingPathComponent(FontList.defaultName)
        let file = options.list.map { URL(fileURLWithPath: $0) } ?? beside
        guard let file, options.list != nil || FileManager.default.fileExists(atPath: file.path) else {
            context.print("error: no font list: \(FontList.defaultName) is not beside the program; "
                + "use --list FILE or --no-list")
            return ExitCode.unusable
        }
        guard let listed = FontList.read(file) else {
            context.print("error: cannot read list \(LibraryTitle.cleaned(file.lastPathComponent))")
            return ExitCode.unusable
        }
        names = listed
    }

    var decks: [DeckFonts] = []
    var isUnreadable = false
    for path in options.decks {
        let file = URL(fileURLWithPath: path)
        do {
            decks.append(try readDeck(file, limits: context.limits))
        } catch {
            // The errors of the reader are bare names of cases; anything that could hold a path is not repeated.
            context.print("error: cannot read deck \(LibraryTitle.cleaned(file.lastPathComponent)): "
                + shownReason("\(error)"))
            isUnreadable = true
        }
    }

    let catalogue = context.makeCatalogue()
    let report = CheckReport(names: names + options.fonts, decks: decks) { catalogue.sources(of: $0) }
    report.lines.forEach(context.print)
    if isUnreadable { return ExitCode.unusable }
    return report.missing == 0 ? ExitCode.success : ExitCode.missing
}

/// The reason of an error as it is printed: never one that could hold a path.
func shownReason(_ reason: String) -> String {
    // By bytes: to `String.contains` a "/" followed by a combining mark is no "/".
    reason.utf8.contains(UInt8(ascii: "/")) ? "unreadable" : LibraryTitle.cleaned(reason)
}

private struct TookTooLong: Error, CustomStringConvertible {
    let description = "took too long"
}

/// Within the limits of the library, as it reads a deck from a stranger.
private func readDeck(_ file: URL, limits: LibraryLimits) throws -> DeckFonts {
    let end = ContinuousClock.now + .seconds(limits.pptxSeconds)
    let tick = { if ContinuousClock.now >= end { throw TookTooLong() } }
    let reader = try ZipReader(file, limits: limits, tick: tick)
    let facts = try PPTXInspector.facts(in: reader, limits: limits, tick: tick)
    return DeckFonts(file: file.lastPathComponent, used: facts.fonts, embedded: facts.embeddedFonts)
}
