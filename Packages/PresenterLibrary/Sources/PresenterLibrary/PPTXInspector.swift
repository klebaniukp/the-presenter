import CoreGraphics
import Foundation

/// What a relationship with `TargetMode="External"` is for.
enum PPTXLinkKind: Hashable, Sendable { case video, audio, media, image, hyperlink, other }

/// A video or audio file inside the deck.
struct PPTXMedia: Equatable, Sendable {
    var part: String // the name of the entry
    var slides: Set<Int> // 1-based; empty: no slide names it itself (a layout or a master does)
}

/// What the checks need to know about a deck. Font and part names come from a stranger: clean them before they are
/// shown, and never log them.
package struct PPTXFacts: Equatable, Sendable {
    var outline = PPTXOutline(slides: [])
    var listedSlides = 0 // above `outline.slides.count` if the deck has more slides than are read
    var slideSize: CGSize? // in EMU; nil: not given
    package var fonts: Set<String> = [] // of the slides, the layouts and masters they use, and their themes
    package var embeddedFonts: Set<String> = []
    /// By kind, the slides concerned (1-based). A kind with no slide is linked from somewhere else in the deck.
    var externalLinks: [PPTXLinkKind: Set<Int>] = [:]
    var media: [PPTXMedia] = [] // embedded video and audio, by part name
    var brokenVideoSlides: Set<Int> = [] // with a video that is neither in the file nor linked
    var missingMediaSlides: Set<Int> = [] // with a shape whose sound or picture is not in the file
    var hasMacros = false
}

/// Why a deck was not read. Next to these, `XMLScanError`, `ZipError` and what `tick` throws.
enum PPTXError: Error, Equatable, Sendable {
    case notPresentation // no content types, or the main part is no presentation
    case missingPart // a part that the deck needs is not in the archive
    case wrongPart // a relationship names a part of another kind
    case repeatedSlide // one slide part is listed twice
    case unsafeTarget // a relationship target leaves the archive
    case tooManyRelationships
}

/// Reads a .pptx from a stranger without unpacking it. External links are noted and never followed.
public enum PPTXInspector {
    /// The slides in show order, with their videos. It gives up after 60 seconds, also on a hung disk.
    public static func outline(of url: URL) async throws -> PPTXOutline {
        try await outline(of: url, limits: LibraryLimits())
    }

    static func outline(of url: URL, limits: LibraryLimits) async throws -> PPTXOutline {
        try await withDeadline(seconds: limits.pptxSeconds) {
            try await runBlocking(stall: nil) { probe in
                let tick = { if probe.isCancelled { throw CancellationError() } }
                return try facts(in: ZipReader(url, limits: limits, tick: tick), limits: limits, tick: tick).outline
            }
        }
    }

    /// All facts about the deck in `reader`. It blocks. `tick` is called again and again; what it throws ends the
    /// work: a cancel or a deadline.
    package static func facts(in reader: ZipReader, limits: LibraryLimits = LibraryLimits(),
                      tick: @escaping () throws -> Void = {}) throws -> PPTXFacts {
        try Deck(reader, limits: limits, tick: tick).read()
    }

    /// The names that a relationship target of the part `source` can mean in the archive (Open Packaging
    /// Conventions): with percent escapes decoded, and as written. Nil if it leaves the archive: a scheme or a host,
    /// a backslash, or ".." above the root. `source` is "" for the package itself.
    static func partNames(of target: String, from source: String) -> [String]? {
        let slash = UInt8(ascii: "/")
        let isForbidden = { (byte: UInt8) in byte == 0 || byte == UInt8(ascii: "\\") }
        let segments = target.utf8.split(separator: slash, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        let isAbsolute = target.utf8.first == slash
        guard !target.utf8.contains(where: isForbidden), !target.utf8.starts(with: "//".utf8),
              segments.first?.utf8.contains(UInt8(ascii: ":")) != true else { return nil }

        var written = isAbsolute ? [] : source.utf8.split(separator: slash).dropLast()
            .map { String(decoding: $0, as: UTF8.self) }
        var decoded = written
        for segment in segments.dropFirst(isAbsolute ? 1 : 0) {
            let plain = segment.removingPercentEncoding ?? segment
            guard !plain.utf8.contains(where: { isForbidden($0) || $0 == slash }) else { return nil }
            switch plain {
            case ".":
                continue
            case "..":
                guard !decoded.isEmpty else { return nil }
                decoded.removeLast()
                written.removeLast()
            default:
                decoded.append(plain)
                written.append(segment)
            }
        }
        return [decoded.joined(separator: "/"), written.joined(separator: "/")]
    }
}

// MARK: - One deck

/// One reading of one deck: not Sendable, used on one thread and thrown away. Every part is read once, and the chain
/// slide, layout, master, theme is not followed further, so relationships that go in a circle cannot hold it.
private final class Deck {
    private struct Relationship {
        enum Target {
            case part(ZipReader.Entry)
            case absent // inside the archive, and not there
            case external
        }

        let id: String
        let type: String // the last step of the type's address, the same in Strict and Transitional files
        let target: Target
    }

    private static let mediaTypes: Set<String> = ["video", "audio", "media"]

    private let reader: ZipReader
    private let limits: LibraryLimits
    private let tick: () throws -> Void
    private var xml: XMLArchive
    private var facts = PPTXFacts()
    private var relationshipsByPart: [String: [Relationship]] = [:] // by the name of the part that has them
    private var relationshipCount = 0
    private var designParts: Set<String> = [] // layouts, masters and themes already read

    init(_ reader: ZipReader, limits: LibraryLimits, tick: @escaping () throws -> Void) {
        self.reader = reader
        self.limits = limits
        self.tick = tick
        xml = XMLArchive(reader, limits: limits, tick: tick)
    }

    func read() throws -> PPTXFacts {
        try readContentTypes()
        guard let main = try parts(of: "", type: "officeDocument").first else { throw PPTXError.notPresentation }
        let slides = try readSlides(listedBy: main)
        try readLinks(slides: slides)
        return facts
    }

    // MARK: Package

    private func readContentTypes() throws {
        guard let types = reader.entry(named: "[Content_Types].xml") else { throw PPTXError.notPresentation }
        try xml.scan(types) { event, _ in
            guard case .start(let tag) = event, tag.name == "Override", let type = tag["ContentType"]?.lowercased(),
                  ["macroenabled", "vbaproject", "activex"].contains(where: type.contains) else { return }
            facts.hasMacros = true
        }
        let hasMacroPart = reader.entries.contains { entry in
            let steps = Self.steps(entry.name.lowercased()).filter { !$0.isEmpty }
            return steps.last == "vbaproject.bin" || steps.dropLast().contains("activex")
        }
        if hasMacroPart { facts.hasMacros = true }
    }

    // MARK: Relationships

    /// The steps of a part name or an address. By bytes: to `String.split` a "/" followed by a combining mark is one
    /// `Character` and no "/", and so is a "prepend" character followed by "/".
    private static func steps(_ name: String) -> [String] {
        name.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private static func isFolder(_ name: String) -> Bool { name.utf8.last == UInt8(ascii: "/") }

    /// The relationships of the part `source`, "" for the package; none if it has no relationships part.
    private func relationships(of source: String) throws -> [Relationship] {
        if let known = relationshipsByPart[source] { return known }
        var steps = Self.steps(source)
        let file = steps.popLast() ?? ""
        let name = (steps + ["_rels", "\(file).rels"]).joined(separator: "/")
        var list: [Relationship] = []
        if let entry = reader.entry(named: name) {
            try xml.scan(entry) { event, path in
                guard case .start(let tag) = event, path == ["Relationships", "Relationship"] else { return }
                relationshipCount += 1
                guard relationshipCount <= limits.relationships else { throw PPTXError.tooManyRelationships }
                list.append(try relationship(tag, of: source))
            }
        }
        relationshipsByPart[source] = list
        return list
    }

    private func relationship(_ tag: XMLTag, of source: String) throws -> Relationship {
        let type = Self.steps(tag["Type"] ?? "").last { !$0.isEmpty } ?? ""
        let isInternal = tag["TargetMode"].map { $0.lowercased() == "internal" } ?? true
        let target: Relationship.Target
        if !isInternal {
            target = .external
        } else if type == "hyperlink" {
            target = .absent // never followed, so nothing to resolve
        } else {
            guard let names = PPTXInspector.partNames(of: tag["Target"] ?? "", from: source) else {
                throw PPTXError.unsafeTarget
            }
            let entry = names.lazy.compactMap { self.reader.entry(named: $0) }.first { !Self.isFolder($0.name) }
            target = entry.map(Relationship.Target.part) ?? .absent
        }
        return Relationship(id: tag["Id"] ?? "", type: type, target: target)
    }

    /// The parts of the archive that `source` names with relationships of this type. One that is not there is an error.
    private func parts(of source: String, type: String) throws -> [ZipReader.Entry] {
        try relationships(of: source).filter { $0.type == type }.compactMap { relationship in
            switch relationship.target {
            case .part(let entry): entry
            case .absent: throw PPTXError.missingPart
            case .external: nil
            }
        }
    }

    private static func byID(_ list: [Relationship]) -> [String: Relationship] {
        Dictionary(list.map { ($0.id, $0) }) { first, _ in first }
    }

    // MARK: Presentation and slides

    /// Reads the presentation and then its slides in its order. Returns the names of their parts.
    private func readSlides(listedBy main: ZipReader.Entry) throws -> [String] {
        var ids: [String] = []
        try xml.scan(main) { event, path in
            guard case .start(let tag) = event else { return }
            if path.count == 1, tag.name != "presentation" { throw PPTXError.notPresentation }
            // The whole path: a section list in the same part has `sldIdLst` and `sldId` elements too.
            if tag.name == "sldId", path == ["presentation", "sldIdLst", "sldId"] {
                facts.listedSlides += 1
                if ids.count < limits.slides { ids.append(tag.reference("id") ?? "") }
            } else if tag.name == "sldSz", path.count == 2, let width = emu(tag["cx"]), let height = emu(tag["cy"]),
                      width > 0, height > 0 {
                facts.slideSize = CGSize(width: width, height: height)
            } else if tag.name == "font", path == ["presentation", "embeddedFontLst", "embeddedFont", "font"] {
                addFont(tag["typeface"], to: &facts.embeddedFonts)
            }
        }

        let listed = Self.byID(try relationships(of: main.name))
        var slides: [String] = []
        var seen: Set<String> = []
        for (index, id) in ids.enumerated() {
            try tick()
            guard let relationship = listed[id], case .part(let entry) = relationship.target else {
                throw PPTXError.missingPart
            }
            guard relationship.type == "slide" else { throw PPTXError.wrongPart }
            guard seen.insert(entry.name).inserted else { throw PPTXError.repeatedSlide }
            let slide = try readSlide(entry, number: index + 1)
            facts.outline.slides.append(slide)
            try readDesign(of: entry.name)
            slides.append(entry.name)
        }
        return slides
    }

    private func readSlide(_ entry: ZipReader.Entry, number: Int) throws -> PPTXOutline.Slide {
        var shapes = VideoShapes(limit: limits.videosPerSlide, slideSize: facts.slideSize)
        var isHidden = false
        try xml.scan(entry) { event, path in
            if case .start(let tag) = event {
                if path.count == 1 {
                    guard tag.name == "sld" else { throw PPTXError.wrongPart }
                    isHidden = tag["show"] == "0" || tag["show"] == "false"
                }
                addRunFont(tag)
            }
            shapes.visit(event, path)
        }

        let named = Self.byID(try relationships(of: entry.name))
        let videos = shapes.found.map { shape in
            let targets = [shape.media, shape.video].compactMap { $0.flatMap { named[$0]?.target } }
            let part = targets.lazy.compactMap { if case .part(let entry) = $0 { entry.name } else { nil } }.first
            let isLinked = targets.contains { if case .external = $0 { true } else { false } }
            if part == nil, !isLinked { facts.brokenVideoSlides.insert(number) }
            return PPTXOutline.Video(part: part, rect: shape.rect, isRotated: shape.isRotated)
        }
        // Only what a shape uses counts: a relationship that nothing on the slide points to may well lead nowhere.
        let isGone = { (ids: [String]) in
            let targets = ids.compactMap { named[$0]?.target }
            return !targets.isEmpty && targets.allSatisfy { if case .absent = $0 { true } else { false } }
        }
        if shapes.media.contains(where: isGone) { facts.missingMediaSlides.insert(number) }
        return PPTXOutline.Slide(isHidden: isHidden, videos: videos)
    }

    // MARK: Fonts

    /// Reads the layout, master and theme that a slide uses, each once.
    private func readDesign(of slide: String) throws {
        try readThemeOverrides(of: slide)
        for layout in try parts(of: slide, type: "slideLayout") where designParts.insert(layout.name).inserted {
            try readRunFonts(in: layout)
            try readThemeOverrides(of: layout.name)
            let masters = try parts(of: layout.name, type: "slideMaster")
            for master in masters where designParts.insert(master.name).inserted {
                try readRunFonts(in: master)
                try readThemeOverrides(of: master.name)
                for theme in try parts(of: master.name, type: "theme") where designParts.insert(theme.name).inserted {
                    try readThemeFonts(in: theme)
                }
            }
        }
    }

    private func readThemeOverrides(of source: String) throws {
        for theme in try parts(of: source, type: "themeOverride") where designParts.insert(theme.name).inserted {
            try readThemeFonts(in: theme)
        }
    }

    private func readRunFonts(in entry: ZipReader.Entry) throws {
        try xml.scan(entry) { event, _ in
            if case .start(let tag) = event { addRunFont(tag) }
        }
    }

    /// The major and minor fonts. The per-script `font` list next to them is left out.
    private func readThemeFonts(in entry: ZipReader.Entry) throws {
        try xml.scan(entry) { event, path in
            guard case .start(let tag) = event, ["latin", "ea", "cs"].contains(tag.name),
                  path.dropLast().last == "majorFont" || path.dropLast().last == "minorFont",
                  path.dropLast(2).last == "fontScheme" else { return }
            addFont(tag["typeface"], to: &facts.fonts)
        }
    }

    private func addRunFont(_ tag: XMLTag) {
        switch tag.name {
        case "latin", "ea", "cs", "sym", "buFont": addFont(tag["typeface"], to: &facts.fonts)
        default: break
        }
    }

    /// Names that start with "+" point to the theme, whose fonts are read there.
    private func addFont(_ typeface: String?, to fonts: inout Set<String>) {
        guard let name = typeface?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              !name.hasPrefix("+"), name.utf8.count <= limits.fontNameBytes, fonts.count < limits.fonts else { return }
        fonts.insert(name)
    }

    // MARK: Links, media and macros

    /// Looks at every relationships part of the archive: a linked workbook, for one, hangs on a chart and not on its
    /// slide. A part that a slide names counts for that slide.
    private func readLinks(slides: [String]) throws {
        var numbers: [String: Int] = [:] // of the slide parts
        var users: [String: Set<Int>] = [:] // the slides that are or name a part
        for (index, slide) in slides.enumerated() {
            numbers[slide] = index + 1
            users[slide, default: []].insert(index + 1)
            for relationship in try relationships(of: slide) {
                guard case .part(let entry) = relationship.target, relationship.type != "slide",
                      relationship.type != "slideLayout" else { continue }
                users[entry.name, default: []].insert(index + 1)
            }
        }

        var media: [String: Set<Int>] = [:]
        for entry in reader.entries {
            try tick()
            guard let source = sourcePart(ofRelationships: entry.name) else { continue }
            var kinds: Set<PPTXLinkKind> = []
            for relationship in try relationships(of: source) {
                if relationship.type == "vbaProject" { facts.hasMacros = true }
                switch relationship.target {
                case .external:
                    kinds.insert(Self.kind(of: relationship.type))
                case .part(let target) where Self.mediaTypes.contains(relationship.type):
                    if let number = numbers[source] {
                        media[target.name, default: []].insert(number) // in place: many slides may use one file
                    } else if media[target.name] == nil {
                        media[target.name] = []
                    }
                case .part, .absent:
                    break
                }
            }
            for kind in kinds { facts.externalLinks[kind, default: []].formUnion(users[source] ?? []) }
        }
        facts.media = media.sorted { $0.key < $1.key }.map { PPTXMedia(part: $0.key, slides: $0.value) }
    }

    /// The part whose relationships the entry `name` holds, "" for the package. Nil if it is no relationships part,
    /// or if its part is not in the archive.
    private func sourcePart(ofRelationships name: String) -> String? {
        var steps = Self.steps(name)
        // The end by bytes too: a "prepend" character before the "." is one `Character` with it.
        guard steps.count >= 2, let file = steps.popLast(), file.lowercased().utf8.suffix(5).elementsEqual(".rels".utf8),
              steps.popLast()?.lowercased() == "_rels" else { return nil }
        let source = (steps + [String(decoding: file.utf8.dropLast(5), as: UTF8.self)]).joined(separator: "/")
        if source.isEmpty { return source }
        guard !Self.isFolder(source) else { return nil }
        return reader.entry(named: source)?.name
    }

    private static func kind(of type: String) -> PPTXLinkKind {
        switch type {
        case "video": .video
        case "audio": .audio
        case "media": .media
        case "image": .image
        case "hyperlink": .hyperlink
        default: .other
        }
    }
}

// MARK: - Video shapes

/// A number of EMU within the range of the file format; nil for anything else.
private func emu(_ text: String?) -> Double? {
    let range: ClosedRange<Int64> = -27_273_042_329_600...27_273_042_316_900
    guard let text, let number = Int64(text), range.contains(number) else { return nil }
    return Double(number)
}

/// An `a:xfrm`, of a picture or of a group.
private struct Transform {
    var offset: CGPoint?
    var size: CGSize?
    var childOffset: CGPoint? // groups only: the area that the members' places count in
    var childSize: CGSize?
    var isRotated = false
    var isFlippedAcross = false
    var isFlippedDown = false
}

/// The pictures of one slide that are videos, with their places, and what the shapes use of pictures and sounds,
/// collected element by element. The slide's own shape tree is not a group here: its transform is all zeros in files
/// from PowerPoint.
private struct VideoShapes {
    struct Shape {
        var media: String? // the relationship of `p14:media`
        var video: String? // the relationship of `a:videoFile`
        var sound: String? // the relationship of `a:audioFile` or `a:wavAudioFile`
        var rect: CGRect?
        var isRotated = false
    }

    private struct Picture {
        let depth: Int
        var transform = Transform()
        var shape = Shape()
        var hasVideoFile = false
        var hasMedia = false
        var hasAudioFile = false
    }

    let limit: Int
    let slideSize: CGSize?
    private(set) var found: [Shape] = []
    /// For each picture or sound that a shape uses, the relationships that name it.
    private(set) var media: [[String]] = []
    private var groups: [Transform] = [] // of the open groups, the outermost first
    private var picture: Picture?

    mutating func visit(_ event: XMLEvent, _ path: [String]) {
        guard let name = path.last else { return }
        switch event {
        case .start(let tag): start(tag, path)
        case .end where name == "grpSp": _ = groups.popLast()
        case .end where name == "pic" && picture?.depth == path.count: endPicture()
        case .end: break
        }
    }

    private mutating func start(_ tag: XMLTag, _ path: [String]) {
        let parent = path.dropLast().last
        switch tag.name {
        case "grpSp":
            groups.append(Transform())
        case "pic" where picture == nil:
            picture = Picture(depth: path.count)
        case "xfrm", "off", "ext", "chOff", "chExt":
            place(tag, path)
        case "videoFile", "quickTimeFile":
            guard path.contains("nvPr") else { return }
            picture?.hasVideoFile = true
            picture?.shape.video = tag.reference("link")
        case "media" where path.contains("nvPr") && parent == "ext":
            picture?.hasMedia = true
            picture?.shape.media = tag.reference("embed") ?? tag.reference("link")
        case "audioFile", "wavAudioFile", "audioCd":
            picture?.hasAudioFile = true
            picture?.shape.sound = tag.reference("link") ?? tag.reference("embed")
        case "blip" where path.contains("spTree"), "snd" where path.contains("spTree"):
            if let id = tag.reference("embed") { media.append([id]) }
        default:
            break
        }
    }

    /// An `xfrm` or one of its children, if it places a picture or a group.
    private mutating func place(_ tag: XMLTag, _ path: [String]) {
        let steps = tag.name == "xfrm" ? path[...] : path.dropLast()
        guard steps.last == "xfrm" else { return }
        let properties = steps.dropLast().last
        let owner = steps.dropLast(2).last
        let change: (inout Transform) -> Void = { transform in
            switch tag.name {
            case "off": transform.offset = Self.point(tag)
            case "chOff": transform.childOffset = Self.point(tag)
            case "ext": transform.size = Self.size(tag)
            case "chExt": transform.childSize = Self.size(tag)
            default:
                transform.isRotated = (tag["rot"].flatMap { Int64($0) } ?? 0) % 21_600_000 != 0
                transform.isFlippedAcross = tag["flipH"] == "1" || tag["flipH"] == "true"
                transform.isFlippedDown = tag["flipV"] == "1" || tag["flipV"] == "true"
            }
        }
        if properties == "spPr", owner == "pic", var current = picture {
            change(&current.transform)
            picture = current
        } else if properties == "grpSpPr", owner == "grpSp", !groups.isEmpty {
            change(&groups[groups.count - 1])
        }
    }

    private static func point(_ tag: XMLTag) -> CGPoint? {
        guard let x = emu(tag["x"]), let y = emu(tag["y"]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func size(_ tag: XMLTag) -> CGSize? {
        guard let width = emu(tag["cx"]), let height = emu(tag["cy"]), width >= 0, height >= 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private mutating func endPicture() {
        guard let picture else { return }
        self.picture = nil
        if picture.hasAudioFile, !picture.hasVideoFile {
            media.append([picture.shape.media, picture.shape.sound].compactMap(\.self))
        }
        // `p14:media` marks sounds too.
        guard picture.hasVideoFile || picture.hasMedia && !picture.hasAudioFile, found.count < limit else { return }
        var shape = picture.shape
        shape.rect = rect(of: picture.transform)
        shape.isRotated = picture.transform.isRotated || groups.contains { $0.isRotated }
        found.append(shape)
    }

    /// The place on the slide, as fractions of it: through every group, from the innermost out. Nil without a
    /// transform, with a group of no size, or far outside any slide. Rotation is not applied.
    private func rect(of transform: Transform) -> CGRect? {
        guard let slideSize, let offset = transform.offset, let size = transform.size else { return nil }
        var left = offset.x, right = offset.x + size.width
        var top = offset.y, bottom = offset.y + size.height
        for group in groups.reversed() {
            guard let origin = group.offset, let extent = group.size, let childOrigin = group.childOffset,
                  let childExtent = group.childSize, extent.width > 0, extent.height > 0, childExtent.width > 0,
                  childExtent.height > 0 else { return nil }
            let across = { (x: CGFloat) in
                let moved = origin.x + (x - childOrigin.x) * (extent.width / childExtent.width)
                return group.isFlippedAcross ? 2 * origin.x + extent.width - moved : moved
            }
            let down = { (y: CGFloat) in
                let moved = origin.y + (y - childOrigin.y) * (extent.height / childExtent.height)
                return group.isFlippedDown ? 2 * origin.y + extent.height - moved : moved
            }
            (left, right) = (across(left), across(right))
            (top, bottom) = (down(top), down(bottom))
        }
        let numbers = [min(left, right) / slideSize.width, min(top, bottom) / slideSize.height,
                       abs(right - left) / slideSize.width, abs(bottom - top) / slideSize.height]
        // The safe-mode player takes no rectangle with a number above 10. This also stops infinities.
        guard numbers.allSatisfy({ abs($0) <= 10 }), numbers[2] > 0, numbers[3] > 0 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}
