import Foundation

/// Why an XML part was not read. Never holds a name or a text from the part.
enum XMLScanError: Error, Equatable, Sendable {
    case documentType // a DOCTYPE, an entity declaration or another "<!"
    case encoding // not UTF-8 or UTF-16
    case malformed
    case tooDeep, tooManyElements, tooManyAttributes, tooManyNamespaces, attributeTooLarge
    case partTooLarge // above the limit for one part
    case totalTooLarge // above what is left of the limit for all parts
}

/// One start tag.
struct XMLTag {
    let name: String // without its prefix
    fileprivate let attributes: [String: String] // by name as written, prefix included
    fileprivate let referencePrefixes: [String]

    /// An attribute without prefix.
    subscript(attribute: String) -> String? { attributes[attribute] }

    /// An attribute of the relationships namespace, such as `r:id`, whatever its prefix and whether the file is
    /// Strict or Transitional.
    func reference(_ attribute: String) -> String? {
        referencePrefixes.lazy.compactMap { attributes["\($0):\(attribute)"] }.first
    }
}

enum XMLEvent { case start(XMLTag), end }

/// The XML parts of one archive, read one by one: each at most `xmlPartBytes`, all together at most `xmlTotalBytes`.
struct XMLArchive {
    private let reader: ZipReader
    private let limits: LibraryLimits
    private let tick: () throws -> Void
    private var left: Int64

    init(_ reader: ZipReader, limits: LibraryLimits, tick: @escaping () throws -> Void) {
        self.reader = reader
        self.limits = limits
        self.tick = tick
        left = limits.xmlTotalBytes
    }

    /// Reads `entry` and hands its elements to `visit`, as `XMLScan.read` does.
    mutating func scan(_ entry: ZipReader.Entry, visit: (XMLEvent, [String]) throws -> Void) throws {
        try tick()
        // What Foundation allocates for one part is freed before the next, not when the whole deck is done.
        try autoreleasepool {
            let data: Data
            do {
                data = try reader.read(entry, limit: min(limits.xmlPartBytes, left), tick: tick)
            } catch ZipError.entryTooLarge {
                throw entry.size > UInt64(clamping: limits.xmlPartBytes) ? XMLScanError.partTooLarge : .totalTooLarge
            }
            left -= Int64(data.count)
            try XMLScan.read(data, limits: limits, tick: tick, visit: visit)
        }
    }
}

/// Reads one XML part from a stranger. `XMLParser` parses it, but only after one pass over the bytes has refused a
/// document type (and with it every entity declaration) and every shape above the limits. The parser is too late for
/// that: it accepts a document type without a word, takes a whole start tag before it reports it, and its time grows
/// with the square of the attributes in one tag.
enum XMLScan {
    /// Calls `visit` at the start and at the end of every element. The second argument holds the names, without
    /// prefixes, from the root to that element. `mc:AlternateContent` counts once: it and its first `mc:Choice` are
    /// not among the names, and other choices and the fallback are left out with all they hold.
    static func read(_ data: Data, limits: LibraryLimits, tick: () throws -> Void,
                     visit: (XMLEvent, [String]) throws -> Void) throws {
        let part = try utf8(data)
        try part.withUnsafeBytes { try check($0, limits: limits, tick: tick) }
        try withoutActuallyEscaping(tick) { tick in
            try withoutActuallyEscaping(visit) { visit in
                try XMLReading(tick: tick, visit: visit).parse(part)
            }
        }
    }

    /// The part in UTF-8 and without its XML declaration, as `XMLParser` gets it. Any other encoding is refused: the
    /// parser follows a declared one, and in UTF-7, for one, a document type passes the check on the bytes.
    private static func utf8(_ data: Data) throws -> Data {
        let head = [UInt8](data.prefix(3))
        var text = data
        var isWide = false
        if head.starts(with: [0xEF, 0xBB, 0xBF]) {
            text = data.dropFirst(3)
        } else if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0x3C, 0]) {
            (text, isWide) = (try narrowed(data, isBigEndian: false), true)
        } else if head.starts(with: [0xFE, 0xFF]) || head.starts(with: [0, 0x3C]) {
            (text, isWide) = (try narrowed(data, isBigEndian: true), true)
        }
        text = Data(text) // indices from zero
        guard !text.contains(0) else { throw XMLScanError.encoding }

        guard text.starts(with: Data("<?xml".utf8)), text.count > 5, isSpace(text[5]) else { return text }
        // A declaration is short; a longer one is not looked through.
        guard let end = text.range(of: Data("?>".utf8), in: 0..<min(text.count, 200)) else {
            throw XMLScanError.malformed
        }
        let declaration = String(decoding: text[..<end.lowerBound], as: UTF8.self)
        if let match = declaration.firstMatch(of: /encoding\s*=\s*["']([^"']*)["']/) {
            let allowed = ["utf-8", "us-ascii"] + (isWide ? ["utf-16", "utf-16le", "utf-16be"] : [])
            guard allowed.contains(match.1.lowercased()) else { throw XMLScanError.encoding }
        }
        return Data(text[end.upperBound...])
    }

    private static func narrowed(_ data: Data, isBigEndian: Bool) throws -> Data {
        guard data.count.isMultiple(of: 2) else { throw XMLScanError.encoding }
        var units = data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 2).map {
                let unit = bytes.loadUnaligned(fromByteOffset: $0, as: UInt16.self)
                return isBigEndian ? UInt16(bigEndian: unit) : UInt16(littleEndian: unit)
            }
        }
        if units.first == 0xFEFF { units.removeFirst() }
        return Data(String(decoding: units, as: UTF16.self).utf8)
    }

    fileprivate static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// One pass, each byte looked at once. It follows the markup as far as the parser would: what it takes for a
    /// comment, a CDATA section, a processing instruction or an attribute value is one for the parser too, and where
    /// a part is not well formed the parser stops.
    private static func check(_ bytes: UnsafeRawBufferPointer, limits: LibraryLimits,
                              tick: () throws -> Void) throws {
        var cursor = Cursor(bytes: bytes)
        cursor.skipSpace()
        // Nothing but space may come first: the parser guesses the encoding from the first bytes.
        guard cursor.isAt("<") else { throw XMLScanError.malformed }
        var declarations: [Int] = [] // namespace declarations of each open element
        var inScope = 0
        var elements = 0
        while cursor.advance(to: UInt8(ascii: "<")) {
            if cursor.take("<!--") {
                try cursor.skip(past: "-->")
            } else if cursor.take("<![CDATA[") {
                try cursor.skip(past: "]]>")
            } else if cursor.take("<!") {
                throw XMLScanError.documentType
            } else if cursor.take("<?") {
                guard String(decoding: cursor.name(), as: UTF8.self).lowercased() != "xml" else {
                    throw XMLScanError.malformed // a second declaration would choose the encoding
                }
                try cursor.skip(past: "?>")
            } else if cursor.take("</") {
                inScope -= declarations.popLast() ?? 0
                try cursor.skip(past: ">")
            } else {
                elements += 1
                guard elements <= limits.xmlElements else { throw XMLScanError.tooManyElements }
                guard declarations.count < limits.xmlDepth else { throw XMLScanError.tooDeep }
                if elements.isMultiple(of: 1_000) { try tick() }
                let tag = try cursor.startTag(limits: limits)
                guard tag.declarations <= limits.xmlNamespaces - inScope else { throw XMLScanError.tooManyNamespaces }
                if !tag.isEmpty {
                    inScope += tag.declarations
                    declarations.append(tag.declarations)
                }
            }
        }
    }
}

/// A position in the bytes of a part. It only moves forward.
private struct Cursor {
    let bytes: UnsafeRawBufferPointer
    private var position = 0 // never above bytes.count

    init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    func isAt(_ text: StaticString) -> Bool {
        guard let base = bytes.baseAddress, text.utf8CodeUnitCount <= bytes.count - position else { return false }
        return memcmp(base + position, text.utf8Start, text.utf8CodeUnitCount) == 0
    }

    mutating func take(_ text: StaticString) -> Bool {
        guard isAt(text) else { return false }
        position += text.utf8CodeUnitCount
        return true
    }

    /// Moves to the next `byte`; false if there is none.
    mutating func advance(to byte: UInt8) -> Bool {
        guard let base = bytes.baseAddress, position < bytes.count,
              let found = memchr(base + position, Int32(byte), bytes.count - position) else { return false }
        position = base.distance(to: UnsafeRawPointer(found))
        return true
    }

    mutating func skip(past text: StaticString) throws {
        guard let base = bytes.baseAddress,
              let found = memmem(base + position, bytes.count - position, text.utf8Start, text.utf8CodeUnitCount)
        else { throw XMLScanError.malformed }
        position = base.distance(to: UnsafeRawPointer(found)) + text.utf8CodeUnitCount
    }

    mutating func skipSpace() {
        while position < bytes.count, XMLScan.isSpace(bytes[position]) { position += 1 }
    }

    /// The bytes up to the next one that cannot be part of a name.
    mutating func name() -> UnsafeRawBufferPointer {
        let start = position
        while position < bytes.count {
            let byte = bytes[position]
            if XMLScan.isSpace(byte) || "/>=<?\"'".utf8.contains(byte) { break }
            position += 1
        }
        return UnsafeRawBufferPointer(rebasing: bytes[start..<position])
    }

    /// The start tag at this position, from its "<" to its ">".
    mutating func startTag(limits: LibraryLimits) throws -> (declarations: Int, isEmpty: Bool) {
        position += 1
        guard !name().isEmpty else { throw XMLScanError.malformed }
        var attributes = 0
        var declarations = 0
        while true {
            skipSpace()
            if take("/>") { return (declarations, true) }
            if take(">") { return (declarations, false) }
            let attribute = name()
            guard !attribute.isEmpty else { throw XMLScanError.malformed }
            attributes += 1
            guard attributes <= limits.xmlAttributes else { throw XMLScanError.tooManyAttributes }
            if attribute.starts(with: "xmlns".utf8), attribute.count == 5 || attribute[5] == UInt8(ascii: ":") {
                declarations += 1
            }
            skipSpace()
            guard take("=") else { throw XMLScanError.malformed }
            skipSpace()
            guard position < bytes.count else { throw XMLScanError.malformed }
            let quote = bytes[position]
            guard quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") else { throw XMLScanError.malformed }
            position += 1
            let start = position
            guard advance(to: quote) else { throw XMLScanError.malformed }
            guard position - start <= limits.xmlAttributeBytes else { throw XMLScanError.attributeTooLarge }
            guard !bytes[start..<position].contains(UInt8(ascii: "<")) else { throw XMLScanError.malformed }
            position += 1
        }
    }
}

/// The delegate of one parse. It is not Sendable and never leaves `XMLScan.read`: `XMLParser` calls it on the calling
/// thread, and only before `parse()` returns.
private final class XMLReading: NSObject, XMLParserDelegate {
    private enum Frame {
        case element
        case alternatives(isTaken: Bool) // mc:AlternateContent
        case choice
    }

    /// Office binds one prefix, "r". A part that binds more is not looked up under all of them.
    private static let prefixLimit = 8

    private let tick: () throws -> Void
    private let visit: (XMLEvent, [String]) throws -> Void
    private var frames: [Frame] = [] // one for each open element that is not skipped
    private var path: [String] = []
    private var skipped = 0 // open elements inside what is left out
    private var elements = 0
    private var referencePrefixes: [String] = []
    private var failure: (any Error)?

    init(tick: @escaping () throws -> Void, visit: @escaping (XMLEvent, [String]) throws -> Void) {
        self.tick = tick
        self.visit = visit
    }

    func parse(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        let isRead = parser.parse()
        if let failure { throw failure }
        guard isRead else { throw XMLScanError.malformed }
    }

    private func stop(_ parser: XMLParser, _ error: any Error) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }

    private func report(_ event: XMLEvent, _ parser: XMLParser) {
        guard failure == nil else { return }
        do {
            try visit(event, path)
        } catch {
            stop(parser, error)
        }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        elements += 1
        if elements.isMultiple(of: 1_000) {
            do { try tick() } catch { return stop(parser, error) }
        }
        if skipped > 0 {
            skipped += 1
            return
        }
        for (key, value) in attributes where key.hasPrefix("xmlns:") && value.hasSuffix("/relationships") {
            let prefix = String(key.dropFirst(6))
            if referencePrefixes.count < Self.prefixLimit, !referencePrefixes.contains(prefix) {
                referencePrefixes.append(prefix)
            }
        }
        let name = elementName.lastIndex(of: ":").map { String(elementName[elementName.index(after: $0)...]) }
            ?? elementName
        if name == "AlternateContent" {
            frames.append(.alternatives(isTaken: false))
        } else if case .alternatives(let isTaken)? = frames.last, name == "Choice" || name == "Fallback" {
            if name == "Choice", !isTaken {
                frames[frames.count - 1] = .alternatives(isTaken: true)
                frames.append(.choice)
            } else {
                skipped = 1
            }
        } else {
            frames.append(.element)
            path.append(name)
            report(.start(XMLTag(name: name, attributes: attributes, referencePrefixes: referencePrefixes)), parser)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        if skipped > 0 {
            skipped -= 1
            return
        }
        guard case .element? = frames.popLast() else { return }
        report(.end, parser)
        _ = path.popLast()
    }

    // A second guard: the check on the bytes lets no declaration through.

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        stop(parser, XMLScanError.documentType)
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?,
                systemID: String?) {
        stop(parser, XMLScanError.documentType)
    }

    func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
                systemID: String?, notationName: String?) {
        stop(parser, XMLScanError.documentType)
    }
}
