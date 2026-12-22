import CoreGraphics
import Foundation
import PresenterCore

/// What on the pages of a PDF would do something in a PDF reader and does nothing here: video, sound and scripts.
///
/// The file is a stranger's. Nothing in it is run, opened or fetched, and no text of it leaves the scan: the result is
/// page numbers and one flag.
struct PDFActiveContent: Sendable {
    var media: [Int] = [] // 1-based, ascending, each once
    var scripts: [Int] = []
    var isComplete = true // false: a limit was reached, or something could not be looked at

    /// Blocking. Calls `probe.progressed()` and checks `probe.isCancelled` at every page, annotation and action. `pages`
    /// is the number of pages to look at, from the first on.
    ///
    /// The CoreGraphics references are not `Sendable` and need not be: they are made here and stay in synchronous
    /// calls on the caller's thread.
    static func scan(_ url: URL, pages: Int, limits: LibraryLimits, probe: BlockingProbe) -> PDFActiveContent {
        // An empty password opens a file that only its owner password restricts.
        guard let document = CGPDFDocument(url as CFURL),
              document.isUnlocked || document.unlockWithPassword("") else { return PDFActiveContent(isComplete: false) }
        // Every dictionary, array and string of a document is invalid once the document is released.
        return withExtendedLifetime(document) {
            var scan = PDFActiveScan(limits: limits, probe: probe)
            let count = min(pages, document.numberOfPages)
            if count < pages { scan.found.isComplete = false }
            for number in stride(from: 1, through: count, by: 1) {
                guard scan.goesOn() else { break }
                guard let page = document.page(at: number)?.dictionary else {
                    scan.found.isComplete = false
                    continue
                }
                scan.look(at: page, number: number)
            }
            return scan.found
        }
    }

    var issues: [PreflightIssue] {
        var issues: [PreflightIssue] = []
        for (found, slides) in [(PageCheck.pdfMedia, media), (PageCheck.pdfScripts, scripts)] where !slides.isEmpty {
            var issue = found
            issue.slides = slides
            issues.append(issue)
        }
        if !isComplete { issues.append(PageCheck.pdfPartlyChecked) }
        return issues
    }
}

/// One run of the scan. It lives no longer than the document whose dictionaries it is given.
private struct PDFActiveScan {
    /// Looked at for one page or annotation, `/AA` and `/Next` together. This is what ends a `/Next` that leads back.
    private static let actionsPerEntry = 16
    /// Of a file name or address. A longer one is not copied: many annotations can share one huge string.
    private static let targetBytes = 4_096
    /// Of an address, looked at for its scheme before anything else is read.
    private static let schemeBytes = 64
    private static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "avi", "mpg", "mpeg", "3gp", "3g2", "wmv", "wma", "asf", "webm", "mkv", "flv", "swf",
        "ogg", "ogv", "mp3", "m4a", "aac", "wav", "aif", "aiff",
    ]

    /// Of one page.
    private struct Kinds {
        var media = false
        var scripts = false
    }

    var found = PDFActiveContent()
    private let probe: BlockingProbe
    private let deadline: ContinuousClock.Instant
    private var annotationsLeft: Int
    private var isStopped = false

    init(limits: LibraryLimits, probe: BlockingProbe) {
        self.probe = probe
        deadline = ContinuousClock.now + .seconds(limits.pdfScanSeconds)
        annotationsLeft = limits.pdfAnnotations
    }

    /// False once the scan is to end: nobody waits for it, or a limit is reached.
    mutating func goesOn() -> Bool {
        probe.progressed()
        if probe.isCancelled || ContinuousClock.now >= deadline { stop() }
        return !isStopped
    }

    private mutating func stop() {
        isStopped = true
        found.isComplete = false
    }

    mutating func look(at page: CGPDFDictionaryRef, number: Int) {
        var kinds = Kinds()
        follow(Self.actions(of: page, under: ["O", "C"]), &kinds)
        var annotations: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations {
            for index in 0..<CGPDFArrayGetCount(annotations) {
                guard goesOn() else { break }
                // Every entry counts, also one that is no dictionary, and one that was seen on another page.
                guard annotationsLeft > 0 else {
                    stop()
                    break
                }
                annotationsLeft -= 1
                var annotation: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation else { continue }
                look(atAnnotation: annotation, &kinds)
            }
        }
        if kinds.media { found.media.append(number) }
        if kinds.scripts { found.scripts.append(number) }
    }

    private mutating func look(atAnnotation annotation: CGPDFDictionaryRef, _ kinds: inout Kinds) {
        if Self.isName(annotation, "Subtype", oneOf: ["Screen", "Movie", "Sound", "RichMedia", "3D"]) {
            kinds.media = true
        }
        var actions: [CGPDFDictionaryRef] = []
        if let action = Self.dictionary(annotation, "A") { actions.append(action) }
        // Not K, F, V and C: they only format the fields of a form.
        actions += Self.actions(of: annotation, under: ["E", "X", "D", "U", "PO", "PC", "PV", "PI"])
        follow(actions, &kinds)
    }

    /// The actions and those that `/Next` chains to them.
    private mutating func follow(_ first: [CGPDFDictionaryRef], _ kinds: inout Kinds) {
        var queue = first
        var index = 0
        while index < queue.count {
            // One action can take CoreGraphics long to read: time, cancel and the stall watch are looked at for each.
            guard goesOn() else { return }
            guard index < Self.actionsPerEntry else {
                found.isComplete = false
                return
            }
            let action = queue[index]
            index += 1
            judge(action, &kinds)

            if let next = Self.dictionary(action, "Next") {
                queue.append(next)
                continue
            }
            var array: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(action, "Next", &array), let array else { continue }
            // No more of the array than can still be looked at: it may have millions of entries.
            let count = CGPDFArrayGetCount(array)
            let room = max(0, Self.actionsPerEntry - queue.count)
            if count > room { found.isComplete = false }
            for position in 0..<min(count, room) {
                var next: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(array, position, &next), let next { queue.append(next) }
            }
        }
    }

    private mutating func judge(_ action: CGPDFDictionaryRef, _ kinds: inout Kinds) {
        if Self.isName(action, "S", oneOf: ["Movie", "Sound", "Rendition", "RichMediaExecute"]) {
            kinds.media = true
        } else if Self.isName(action, "S", oneOf: ["JavaScript"]) {
            kinds.scripts = true
        } else if Self.isName(action, "S", oneOf: ["Launch"]) {
            if isMediaFile(file(of: action)) || isMediaFile(windowsFile(of: action)) {
                kinds.media = true
            } else {
                kinds.scripts = true
            }
        } else if Self.isName(action, "S", oneOf: ["GoToR"]) {
            if isMediaFile(file(of: action)) { kinds.media = true }
        } else if Self.isName(action, "S", oneOf: ["URI"]) {
            if isMediaFile(localAddress(of: action)) { kinds.media = true }
        }
    }

    /// `/URI` without its `#` and `?` parts, if it names a file of this computer. A web link is not followed by the
    /// player and is not reported, so it is left alone before its length is looked at.
    private mutating func localAddress(of action: CGPDFDictionaryRef) -> String? {
        var string: CGPDFStringRef?
        if CGPDFDictionaryGetString(action, "URI", &string), let string, let scheme = Self.scheme(of: string),
           scheme != "file", scheme != "run" { return nil }
        guard let address = text(action, "URI") else { return nil }
        return String(address.prefix { $0 != "#" && $0 != "?" })
    }

    /// `/F`: a name, or a file specification.
    private mutating func file(of action: CGPDFDictionaryRef) -> String? {
        if let name = text(action, "F") { return name }
        guard let specification = Self.dictionary(action, "F") else { return nil }
        return text(specification, "UF") ?? text(specification, "F")
    }

    private mutating func windowsFile(of action: CGPDFDictionaryRef) -> String? {
        guard let parameters = Self.dictionary(action, "Win") else { return nil }
        return text(parameters, "F")
    }

    private mutating func text(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var string: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, key, &string), let string else { return nil }
        guard CGPDFStringGetLength(string) <= Self.targetBytes else {
            found.isComplete = false
            return nil
        }
        return CGPDFStringCopyTextString(string) as String?
    }

    private func isMediaFile(_ name: String?) -> Bool {
        guard let name, let dot = name.lastIndex(of: ".") else { return false }
        return Self.mediaExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// Lower case, from the first bytes where they are. Nil for a relative address, and for a single letter before the
    /// colon, which is a drive.
    private static func scheme(of address: CGPDFStringRef) -> String? {
        guard let bytes = CGPDFStringGetBytePtr(address) else { return nil }
        let start = UnsafeBufferPointer(start: bytes, count: min(CGPDFStringGetLength(address), schemeBytes))
        guard let colon = start.firstIndex(of: UInt8(ascii: ":")), colon > 1 else { return nil }
        let name = String(decoding: start[..<colon], as: UTF8.self)
        guard let first = name.first, first.isASCII, first.isLetter,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return name.lowercased()
    }

    private static func actions(of dictionary: CGPDFDictionaryRef, under keys: [String]) -> [CGPDFDictionaryRef] {
        guard let additional = self.dictionary(dictionary, "AA") else { return [] }
        return keys.compactMap { self.dictionary(additional, $0) }
    }

    private static func dictionary(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(dictionary, key, &value) ? value : nil
    }

    /// Compared where it is: a name of a hostile file can be of any length.
    private static func isName(_ dictionary: CGPDFDictionaryRef, _ key: String, oneOf names: [String]) -> Bool {
        var name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &name), let name else { return false }
        return names.contains { strcmp(name, $0) == 0 }
    }
}
