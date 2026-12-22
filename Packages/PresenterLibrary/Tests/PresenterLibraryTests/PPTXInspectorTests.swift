import CoreGraphics
import Foundation
import os
import Testing
@testable import PresenterLibrary

private typealias Deck = TestPPTX
private typealias Slide = TestPPTX.Slide
private typealias Relationship = TestPPTX.Relationship

private let width = TestPPTX.width
private let height = TestPPTX.height

/// Writes `archive` to a new folder, hands it to `body` and removes the folder.
private func inFile<Result>(_ archive: Data, _ body: (URL) throws -> Result) throws -> Result {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("deck.pptx")
    try archive.write(to: url)
    return try body(url)
}

private func facts(_ deck: Deck, limits: LibraryLimits = LibraryLimits()) throws -> PPTXFacts {
    try inFile(deck.archive()) { try PPTXInspector.facts(in: ZipReader($0, limits: limits), limits: limits) }
}

/// The videos of a one-slide deck with these shapes and one embedded video that every shape may name.
private func videos(_ shapes: String) throws -> [PPTXOutline.Video] {
    var deck = Deck([Slide("slide1.xml", shapes: shapes, relationships: Deck.videoRelationships())])
    deck["ppt/media/movie.mp4"] = "movie"
    return try #require(facts(deck).outline.slides.first).videos
}

/// Equal but for the last bits of a division.
private func isNear(_ rect: CGRect?, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Bool {
    guard let rect else { return false }
    let pairs = [(rect.minX, x), (rect.minY, y), (rect.width, width), (rect.height, height)]
    return pairs.allSatisfy { abs($0.0 - $0.1) < 1e-9 }
}

/// A deck that goes through every part of the inspector: the mutations start from it.
private func richDeck() -> Deck {
    let group = Deck.group(Deck.video(), offset: (100, 100), size: (400, 400), childOffset: (0, 0),
                           childSize: (800, 800))
    let alternatives = "<mc:AlternateContent><mc:Choice Requires=\"p14\">\(group)</mc:Choice>"
        + "<mc:Fallback>\(Deck.video())</mc:Fallback></mc:AlternateContent>"
    let fonts = Deck.text("<a:latin typeface=\"Run\"/><a:ea typeface=\"+mn-ea\"/><a:sym typeface=\"Symbols\"/>")
    var deck = Deck([
        Slide("slide1.xml", shapes: alternatives + fonts,
              relationships: Deck.videoRelationships() + [.external("rId9", "image"),
                                                          Relationship("rId8", "chart", "../charts/chart1.xml")]),
        Slide("slide2.xml", shapes: Deck.video(media: nil), attributes: "show=\"0\""),
    ], presentation: "<p:embeddedFontLst><p:embeddedFont><p:font typeface=\"Embedded\"/></p:embeddedFont>"
        + "</p:embeddedFontLst>")
    deck["ppt/media/movie.mp4"] = "movie"
    deck["ppt/charts/chart1.xml"] = deck.part("p:chart", "")
    deck["ppt/charts/_rels/chart1.xml.rels"] = deck.relationships([.external("rId1", "oleObject")])
    return deck
}

/// One at a time, because some measure time.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct PPTXInspectorTests {
    // MARK: Slides

    @Test func slidesComeInTheOrderOfThePresentation() async throws {
        let files = ["slide3.xml", "slide1.xml", "slide2.xml"]
        let slides = files.enumerated().map { index, file in
            Slide(file, shapes: Deck.video(xfrm: Deck.xfrm(width / 10 * index, 0, width / 10, height)),
                  relationships: Deck.videoRelationships())
        }
        // A section list, as PowerPoint writes it, names the slides once more.
        var deck = Deck(slides, presentation: """
            <p:extLst><p:ext uri="{521415D9}"><p14:sectionLst><p14:section name="All"><p14:sldIdLst>\
            <p14:sldId id="256"/><p14:sldId id="257"/></p14:sldIdLst></p14:section></p14:sectionLst></p:ext></p:extLst>
            """)
        deck["ppt/media/movie.mp4"] = "movie"

        let facts = try facts(deck)
        #expect(facts.listedSlides == 3)
        #expect(facts.slideSize == CGSize(width: width, height: height))
        #expect(facts.outline.slides.map { $0.videos.first?.rect?.minX } == [0, 0.1, 0.2])
        #expect(facts.outline.slides.allSatisfy { !$0.isHidden })
        #expect(facts.brokenVideoSlides.isEmpty)

        // The same through the public function.
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("deck.pptx")
        try deck.archive().write(to: url)
        #expect(try await PPTXInspector.outline(of: url) == facts.outline)
    }

    @Test func hiddenSlidesAreMarked() throws {
        let deck = Deck(["show=\"0\"", "", "show=\"false\"", "show=\"1\""].enumerated().map {
            Slide("slide\($0 + 1).xml", attributes: $1)
        })
        #expect(try facts(deck).outline.slides.map(\.isHidden) == [true, false, true, false])
    }

    @Test func strictDecksReadAsTransitionalOnes() throws {
        let read = try [false, true].map { isStrict in
            var deck = Deck([Slide("slide1.xml", shapes: Deck.video() + Deck.text("<a:latin typeface=\"Run\"/>"),
                                   relationships: Deck.videoRelationships())], isStrict: isStrict)
            deck["ppt/media/movie.mp4"] = "movie"
            #expect(deck["ppt/presentation.xml"].contains("purl.oclc.org") == isStrict)
            return try facts(deck)
        }
        #expect(read[0] == read[1])
        #expect(read[1].fonts == ["Run", "Major Latin", "Minor Latin"])
        #expect(read[1].outline.slides.map { $0.videos.map(\.part) } == [["ppt/media/movie.mp4"]])
    }

    @Test func slidesAndVideosAboveTheLimitsAreLeftOut() throws {
        var limits = LibraryLimits()
        limits.slides = 3
        limits.videosPerSlide = 2
        let slides = (1...5).map {
            Slide("slide\($0).xml", shapes: String(repeating: Deck.video(), count: 4),
                  relationships: Deck.videoRelationships())
        }
        var deck = Deck(slides)
        deck["ppt/media/movie.mp4"] = "movie"
        let capped = try facts(deck, limits: limits)
        #expect(capped.outline.slides.map(\.videos.count) == [2, 2, 2])
        #expect(capped.listedSlides == 5)

        // A list that is absurdly long: only the first ones are read.
        var endless = Deck()
        let ids = String(repeating: "<p:sldId id=\"256\" r:id=\"rIdSlide0\"/>", count: 100_000)
        endless["ppt/presentation.xml"] = endless.part("p:presentation", "<p:sldIdLst>\(ids)</p:sldIdLst>")
        #expect(throws: PPTXError.repeatedSlide) { try facts(endless) }
        limits.slides = 1
        #expect(try facts(endless, limits: limits).listedSlides == 100_000)
    }

    // MARK: Targets

    @Test func targetsAreResolvedAsOpenPackagingSays() {
        let slide = "ppt/slides/slide1.xml"
        #expect(PPTXInspector.partNames(of: "../media/a.mp4", from: slide) == ["ppt/media/a.mp4", "ppt/media/a.mp4"])
        #expect(PPTXInspector.partNames(of: "/ppt/media/a.mp4", from: slide)?.first == "ppt/media/a.mp4")
        #expect(PPTXInspector.partNames(of: "./b/../a.xml", from: slide)?.first == "ppt/slides/a.xml")
        #expect(PPTXInspector.partNames(of: "../../a.xml", from: slide)?.first == "a.xml")
        #expect(PPTXInspector.partNames(of: "ppt/a.xml", from: "")?.first == "ppt/a.xml")
        #expect(PPTXInspector.partNames(of: "my%20a.mp4", from: slide)
            == ["ppt/slides/my a.mp4", "ppt/slides/my%20a.mp4"])
        for target in ["../a", "/../a", "%2e%2e/a"] {
            #expect(PPTXInspector.partNames(of: target, from: "") == nil, "\(target)")
        }
    }

    @Test func absoluteAndRelativeTargetsFindTheirParts() throws {
        var deck = Deck([Slide("slide1.xml", shapes: Deck.video() + Deck.video(media: "rId3", link: nil),
                               relationships: Deck.videoRelationships("/ppt/media/movie.mp4")
                                   + [Relationship("rId3", "media", "../media/my%20movie.mp4")])])
        deck["ppt/_rels/presentation.xml.rels"] = deck.relationships(
            [Relationship("rIdSlide0", "slide", "/ppt/slides/slide1.xml")])
        deck["_rels/.rels"] = deck.relationships([Relationship("rId1", "officeDocument", "/PPT/Presentation.xml")])
        deck["ppt/media/movie.mp4"] = "movie"
        deck["ppt/media/my movie.mp4"] = "movie"
        let facts = try facts(deck)
        #expect(facts.outline.slides.first?.videos.map(\.part) == ["ppt/media/movie.mp4", "ppt/media/my movie.mp4"])
        #expect(facts.media == [PPTXMedia(part: "ppt/media/movie.mp4", slides: [1]),
                                PPTXMedia(part: "ppt/media/my movie.mp4", slides: [1])])
    }

    @Test(arguments: ["../../../outside.xml", "/../outside.xml", "..\\..\\outside.xml", "file:///etc/passwd",
                      "//server/share/a.xml", "C:/a.xml", "%2e%2e/%2E%2E/%2e%2e/a.xml", "..%2F..%2F..%2Fa.xml",
                      "http://example.com/a.xml"])
    func targetsThatLeaveTheArchiveAreRefused(target: String) throws {
        for type in ["media", "slideLayout", "chart"] {
            let deck = Deck([Slide("slide1.xml", relationships: [Relationship("rId5", type, target)])])
            #expect(throws: PPTXError.unsafeTarget, "\(type)") { try facts(deck) }
        }
        var root = Deck()
        root["_rels/.rels"] = root.relationships([Relationship("rId1", "officeDocument", target)])
        #expect(throws: PPTXError.unsafeTarget) { try facts(root) }
        // Also in a part that no slide leads to.
        var other = Deck()
        other["ppt/other.xml"] = "<a/>"
        other["ppt/_rels/other.xml.rels"] = other.relationships([Relationship("rId1", "image", target)])
        #expect(throws: PPTXError.unsafeTarget) { try facts(other) }
        // A hyperlink is never followed, so its target says nothing.
        let link = Deck([Slide("slide1.xml", relationships: [Relationship("rId5", "hyperlink", target)])])
        #expect(try facts(link).outline.slides.count == 1)
    }

    // MARK: Links, media, macros

    @Test func externalRelationshipsAreNotedAndNotFollowed() throws {
        var deck = Deck([
            Slide("slide1.xml", shapes: Deck.video(), relationships: [
                .external("rIdMedia", "media", "file:///Elsewhere/movie.mp4"),
                .external("rIdVideo", "video", "../../../../movie.mp4"),
                .external("rId3", "hyperlink", "https://example.com"),
            ]),
            Slide("slide2.xml", relationships: [.external("rId3", "audio"), .external("rId4", "image"),
                                                Relationship("rId5", "chart", "../charts/chart1.xml")]),
            Slide("slide3.xml", relationships: [Relationship("rId6", "image", "../x.png", mode: "external")]),
        ])
        deck["ppt/charts/chart1.xml"] = deck.part("p:chart", "")
        deck["ppt/charts/_rels/chart1.xml.rels"] = deck.relationships([.external("rId1", "oleObject")])
        deck["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = deck.relationships(
            [Relationship("rId2", "theme", "../theme/theme1.xml"), .external("rId7", "font")])
        let linked = try facts(deck)
        #expect(linked.externalLinks == [.media: [1], .video: [1], .hyperlink: [1], .audio: [2], .image: [2, 3],
                                        .other: [2]])
        #expect(linked.outline.slides.first?.videos == [
            PPTXOutline.Video(part: nil, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), isRotated: false),
        ])
        #expect(linked.media.isEmpty)
        #expect(linked.brokenVideoSlides.isEmpty)

        // Linked from a master only: no slide is named.
        var master = Deck()
        master["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = master.relationships(
            [Relationship("rId2", "theme", "../theme/theme1.xml"), .external("rId7", "image")])
        #expect(try facts(master).externalLinks == [.image: []])
    }

    @Test func embeddedMediaAreListedAndSoundIsNoVideo() throws {
        let sound = Deck.video(media: "rIdM", link: "rIdA", element: "audioFile")
        let quickTime = Deck.video(media: nil, element: "quickTimeFile")
        let shared = [Relationship("rIdM", "media", "../media/sound.m4a"),
                      Relationship("rIdA", "audio", "../media/sound.m4a")]
        var deck = Deck([
            Slide("slide1.xml", shapes: sound + Deck.video(), relationships: shared + Deck.videoRelationships()),
            Slide("slide2.xml", shapes: quickTime, relationships: Deck.videoRelationships()),
            Slide("slide3.xml", shapes: Deck.video() + Deck.video(media: "gone", link: nil),
                  relationships: Deck.videoRelationships("../media/absent.mp4")),
        ])
        deck["ppt/media/movie.mp4"] = "movie"
        deck["ppt/media/sound.m4a"] = "sound"
        deck["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = deck.relationships(
            [Relationship("rId1", "slideMaster", "../slideMasters/slideMaster1.xml"),
             Relationship("rId2", "video", "../media/background.wmv")])
        deck["ppt/media/background.wmv"] = "movie"
        let facts = try facts(deck)
        #expect(facts.outline.slides.map { $0.videos.map(\.part) }
            == [["ppt/media/movie.mp4"], ["ppt/media/movie.mp4"], [nil, nil]])
        #expect(facts.media == [PPTXMedia(part: "ppt/media/background.wmv", slides: []),
                                PPTXMedia(part: "ppt/media/movie.mp4", slides: [1, 2]),
                                PPTXMedia(part: "ppt/media/sound.m4a", slides: [1])])
        #expect(facts.brokenVideoSlides == [3])
    }

    @Test func macrosAreFound() throws {
        #expect(try !facts(Deck()).hasMacros)

        var typed = Deck()
        typed["[Content_Types].xml"] = Deck.contentTypes(main: "ms-powerpoint.presentation.macroEnabled")
        #expect(try facts(typed).hasMacros)

        for name in ["ppt/vbaProject.bin", "ppt/activeX/activeX1.xml"] {
            var deck = Deck()
            deck[name] = "<a/>"
            #expect(try facts(deck).hasMacros, "\(name)")
        }

        var renamed = Deck()
        renamed["ppt/code.bin"] = "code"
        renamed["ppt/_rels/presentation.xml.rels"] = renamed["ppt/_rels/presentation.xml.rels"].replacingOccurrences(
            of: "</Relationships>", with: "<Relationship Id=\"rIdCode\" Type=\"urn:x/relationships/vbaProject\" "
                + "Target=\"code.bin\"/></Relationships>")
        #expect(try facts(renamed).hasMacros)
    }

    // MARK: Names that are told apart by their bytes

    // To `String.split` a "/" followed by a combining mark is one `Character` and no "/", and so is a "prepend"
    // character followed by "/". The archive and PowerPoint see a "/" there.

    @Test func targetsWithAMarkAfterASlashAreResolvedByBytes() {
        let slide = "ppt/slides/slide1.xml"
        #expect(PPTXInspector.partNames(of: "../\u{301}a.xml", from: slide)?.first == "ppt/\u{301}a.xml")
        #expect(PPTXInspector.partNames(of: "..\u{301}/a.xml", from: slide)?.first == "ppt/slides/..\u{301}/a.xml")
        #expect(PPTXInspector.partNames(of: "../../../\u{301}a.xml", from: slide) == nil)
    }

    @Test(arguments: ["ppt/activeX/\u{301}a.xml", "ppt\u{600}/vbaProject.bin", "ppt/x\u{600}/activeX/a.xml"])
    func macrosAreFoundBehindAMark(name: String) throws {
        var deck = Deck()
        deck[name] = "<a/>"
        #expect(try facts(deck).hasMacros)
    }

    @Test func theTypeOfARelationshipIsItsLastStepByBytes() throws {
        var deck = Deck()
        deck["ppt/code.bin"] = "code"
        deck["ppt/_rels/presentation.xml.rels"] = deck["ppt/_rels/presentation.xml.rels"].replacingOccurrences(
            of: "</Relationships>", with: "<Relationship Id=\"rIdCode\" Type=\"urn:x\u{600}/vbaProject\" "
                + "Target=\"code.bin\"/></Relationships>")
        #expect(try facts(deck).hasMacros)
    }

    @Test func aSlideWhosePartNameBeginsWithAMarkHasItsRelationships() throws {
        let deck = Deck([Slide("\u{301}slide1.xml", relationships: [.external("rId3", "hyperlink")])])
        #expect(try facts(deck).externalLinks == [.hyperlink: [1]])
    }

    @Test(arguments: ["\u{301}chart1.xml", "chart\u{600}"])
    func aLinkOnAPartWithSuchANameIsFound(name: String) throws {
        var deck = Deck([Slide("slide1.xml", relationships: [Relationship("rId5", "chart", "../charts/\(name)")])])
        deck["ppt/charts/\(name)"] = deck.part("p:chart", "")
        deck["ppt/charts/_rels/\(name).rels"] = deck.relationships([.external("rId1", "oleObject")])
        #expect(try facts(deck).externalLinks == [.other: [1]])
    }

    /// Neither a folder of the archive is a part, nor has it relationships.
    @Test func aFolderBehindAPrependCharacterIsNoPart() throws {
        var deck = Deck([Slide("slide1.xml", relationships: [Relationship("rId5", "video", "../media/x\u{600}/")])])
        deck["ppt/media/x\u{600}/"] = ""
        deck["ppt/media/x\u{600}/_rels/.rels"] = deck.relationships([.external("rId1", "image")])
        let read = try facts(deck)
        #expect(read.media.isEmpty)
        #expect(read.externalLinks.isEmpty)
    }

    // MARK: Video places

    @Test func alternateContentCountsOnce() throws {
        let one = "<a:latin typeface=\"Chosen\"/>"
        let other = "<a:latin typeface=\"Not chosen\"/>"
        let shapes = "<mc:AlternateContent><mc:Choice Requires=\"p14\">\(Deck.video())\(Deck.text(one))</mc:Choice>"
            + "<mc:Choice Requires=\"a14\">\(Deck.video())\(Deck.text(other))</mc:Choice>"
            + "<mc:Fallback>\(Deck.video())\(Deck.text(other))</mc:Fallback></mc:AlternateContent>"
        var deck = Deck([Slide("slide1.xml", shapes: shapes + Deck.text("<a:latin typeface=\"After\"/>"),
                               relationships: Deck.videoRelationships())])
        deck["ppt/media/movie.mp4"] = "movie"
        let facts = try facts(deck)
        #expect(facts.outline.slides.first?.videos.count == 1)
        #expect(facts.fonts == ["Chosen", "After", "Major Latin", "Minor Latin"])

        // Between a group's parts and inside a picture's, the wrappers are not seen either.
        let wrapped = "<mc:AlternateContent><mc:Choice Requires=\"p14\">"
            + Deck.xfrm(width / 2, 0, width / 4, height / 4) + "</mc:Choice></mc:AlternateContent>"
        #expect(isNear(try videos(Deck.video(xfrm: wrapped)).first?.rect, 0.5, 0, 0.25, 0.25))
    }

    @Test func groupsPlaceTheirVideos() throws {
        // A picture at (200, 100), 400 by 200, in a group that halves, in a group that doubles and moves.
        let picture = Deck.video(xfrm: Deck.xfrm(width / 5, height / 5, width / 5, height / 5))
        let inner = Deck.group(picture, offset: (width / 10, height / 10), size: (width / 2, height / 2),
                               childOffset: (0, 0), childSize: (width, height))
        let outer = Deck.group(inner, offset: (width / 4, height / 4), size: (width, height),
                               childOffset: (width / 10, height / 10), childSize: (width / 2, height / 2))
        let found = try videos(picture + inner + outer)
        #expect(found.count == 3)
        #expect(isNear(found[0].rect, 0.2, 0.2, 0.2, 0.2))
        #expect(isNear(found[1].rect, 0.2, 0.2, 0.1, 0.1))
        #expect(isNear(found[2].rect, 0.45, 0.45, 0.2, 0.2))
        #expect(found.allSatisfy { !$0.isRotated && $0.part == "ppt/media/movie.mp4" })
    }

    @Test func groupsOfNoSizeAndPicturesWithoutAPlaceGiveNone() throws {
        let picture = Deck.video()
        let zero = [((0, height), (width, height)), ((width, 0), (width, height)),
                    ((width, height), (0, height)), ((width, height), (width, 0))]
        for (size, childSize) in zero {
            let group = Deck.group(picture, offset: (0, 0), size: size, childOffset: (0, 0), childSize: childSize)
            // Also when a good group is around it.
            let around = Deck.group(group, offset: (0, 0), size: (width, height), childOffset: (0, 0),
                                    childSize: (width, height))
            #expect(try videos(group + around).map(\.rect) == [nil, nil], "\(size) \(childSize)")
        }
        #expect(try videos("<p:grpSp><p:grpSpPr/>\(picture)</p:grpSp>").map(\.rect) == [nil])
        let unplaced = ["", "<a:xfrm/>", "<a:xfrm><a:off x=\"0\" y=\"0\"/></a:xfrm>", Deck.xfrm(0, 0, 0, height),
                        Deck.xfrm(0, 0, -1, height), Deck.xfrm(.max, 0, width, height),
                        Deck.xfrm(0, 0, 27_273_042_316_900, height),
                        "<a:xfrm><a:off x=\"1.5cm\" y=\"0\"/><a:ext cx=\"1\" cy=\"1\"/></a:xfrm>"]
        #expect(try videos(unplaced.map { Deck.video(xfrm: $0) }.joined()).map(\.rect)
            == Array(repeating: nil, count: unplaced.count))
        // Sizes that multiply out of all bounds through many groups.
        var deep = Deck.video(xfrm: Deck.xfrm(1, 1, 1, 1))
        for _ in 0..<60 {
            deep = Deck.group(deep, offset: (0, 0), size: (27_000_000_000_000, 1), childOffset: (0, 0),
                              childSize: (1, 1))
        }
        #expect(try videos(deep).map(\.rect) == [nil])
    }

    @Test func rotationAndFlipsAreSeen() throws {
        let turned = Deck.video(xfrm: Deck.xfrm(0, 0, width, height, attributes: "rot=\"5400000\""))
        let full = Deck.video(xfrm: Deck.xfrm(0, 0, width, height, attributes: "rot=\"21600000\""))
        let small = Deck.video(xfrm: Deck.xfrm(0, 0, width / 4, height / 4))
        let group = { (attributes: String) in
            Deck.group(small, offset: (0, 0), size: (width, height), childOffset: (0, 0), childSize: (width, height),
                       attributes: attributes)
        }
        let found = try videos(turned + full + group("rot=\"60000\"") + group("flipH=\"1\"") + group("flipV=\"true\""))
        #expect(found.map(\.isRotated) == [true, false, true, false, false])
        #expect(isNear(found[3].rect, 0.75, 0, 0.25, 0.25))
        #expect(isNear(found[4].rect, 0, 0.75, 0.25, 0.25))
    }

    // MARK: Fonts

    @Test func fontsComeFromEveryPlaceTheTextUses() throws {
        let run = Deck.text("""
            <a:latin typeface="Run Latin"/><a:ea typeface="Run Asian"/><a:cs typeface="Run Complex"/>\
            <a:sym typeface="Run Symbol"/>
            """)
        let bullet = "<p:sp><p:txBody><a:p><a:pPr><a:buFont typeface=\"Bullet\"/></a:pPr></a:p></p:txBody></p:sp>"
        let table = "<p:graphicFrame><a:graphic><a:graphicData><a:tbl><a:tr><a:tc>"
            + Deck.text("<a:latin typeface=\" Cell \"/>") + "</a:tc></a:tr></a:tbl></a:graphicData></a:graphic>"
            + "</p:graphicFrame>"
        let references = Deck.text("<a:latin typeface=\"+mn-lt\"/><a:ea typeface=\"\"/><a:cs typeface=\"+mj-cs\"/>")
        var deck = Deck([Slide("slide1.xml", shapes: run + bullet + table + references),
                         Slide("slide2.xml", shapes: run)])
        deck["ppt/slideLayouts/slideLayout1.xml"] = deck.part("p:sldLayout", deck.tree(
            Deck.text("<a:latin typeface=\"Layout\"/>")))
        deck["ppt/slideMasters/slideMaster1.xml"] = deck.part("p:sldMaster", deck.tree("")
            + "<p:txStyles><p:titleStyle><a:lvl1pPr><a:defRPr><a:latin typeface=\"Master\"/></a:defRPr></a:lvl1pPr>"
            + "</p:titleStyle></p:txStyles>")
        deck["ppt/theme/theme1.xml"] = deck.part("a:theme", """
            <a:themeElements><a:fontScheme name="x"><a:majorFont><a:latin typeface="Major"/>\
            <a:ea typeface="Major Asian"/><a:cs typeface="Major Complex"/><a:font script="Jpan" typeface="Script"/>\
            </a:majorFont><a:minorFont><a:latin typeface="Minor"/><a:ea typeface="Minor Asian"/>\
            <a:cs typeface="Minor Complex"/></a:minorFont></a:fontScheme></a:themeElements>\
            <a:objectDefaults><a:spDef><a:latin typeface="Default only"/></a:spDef></a:objectDefaults>
            """)
        // A second master, layout and theme that no slide uses, and notes: their fonts are never shown.
        deck["ppt/slideLayouts/slideLayout2.xml"] = deck.part("p:sldLayout", deck.tree(
            Deck.text("<a:latin typeface=\"Unused layout\"/>")))
        deck["ppt/theme/theme2.xml"] = deck.theme(major: "Unused major", minor: "Unused minor")
        deck["ppt/notesSlides/notesSlide1.xml"] = deck.part("p:notes", deck.tree(
            Deck.text("<a:latin typeface=\"Notes\"/>")))
        #expect(try facts(deck).fonts == [
            "Run Latin", "Run Asian", "Run Complex", "Run Symbol", "Bullet", "Cell", "Layout", "Master", "Major",
            "Major Asian", "Major Complex", "Minor", "Minor Asian", "Minor Complex",
        ])

        // A theme override of a layout brings its own fonts.
        deck["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = deck.relationships(
            [Relationship("rId1", "slideMaster", "../slideMasters/slideMaster1.xml"),
             Relationship("rId2", "themeOverride", "../theme/themeOverride1.xml")])
        deck["ppt/theme/themeOverride1.xml"] = deck.part("a:themeOverride", """
            <a:fontScheme name="y"><a:majorFont><a:latin typeface="Override"/></a:majorFont></a:fontScheme>
            """)
        #expect(try facts(deck).fonts.contains("Override"))
    }

    @Test func embeddedFontsAreListed() throws {
        let fonts = ["One", "Two", ""].map {
            "<p:embeddedFont><p:font typeface=\"\($0)\"/><p:regular r:id=\"rId9\"/></p:embeddedFont>"
        }.joined()
        let facts = try facts(Deck(presentation: "<p:embeddedFontLst>\(fonts)</p:embeddedFontLst>"))
        #expect(facts.embeddedFonts == ["One", "Two"])
        #expect(!facts.fonts.contains("One"))
    }

    @Test func fontNamesAreLimited() throws {
        var limits = LibraryLimits()
        limits.fonts = 3
        limits.fontNameBytes = 12
        let many = (1...9).map { Deck.text("<a:latin typeface=\"Font \($0)\"/>") }.joined()
        let long = Deck.text("<a:latin typeface=\"A name that is too long\"/>")
        let facts = try facts(Deck([Slide("slide1.xml", shapes: long + many)]), limits: limits)
        #expect(facts.fonts == ["Font 1", "Font 2", "Font 3"])
    }

    // MARK: Hostile XML

    /// A slide that uses `entity` as a font name, under the document type `type`.
    private func deck(documentType type: String, entity: String = "f") -> Deck {
        var deck = Deck()
        deck["ppt/slides/slide1.xml"] = "<?xml version=\"1.0\"?>\(type)<p:sld \(deck.namespaces)>"
            + Deck.text("<a:latin typeface=\"&\(entity);\"/>") + "</p:sld>"
        return deck
    }

    /// The bombs are small, so that a parser that expands them all needs a few megabytes and no more.
    @Test func documentTypesAndEntitiesAreRefused() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let secret = folder.appendingPathComponent("secret.txt")
        try Data("Secret".utf8).write(to: secret)

        var laughs = "<!ENTITY l0 \"lol\">"
        for level in 1...5 {
            laughs += "<!ENTITY l\(level) \"" + String(repeating: "&l\(level - 1);", count: 10) + "\">"
        }
        let decks = [
            "internal": deck(documentType: "<!DOCTYPE p:sld [<!ENTITY f \"Sentinel\">]>"),
            "external": deck(documentType: "<!DOCTYPE p:sld [<!ENTITY f SYSTEM \"\(secret.absoluteString)\">]>"),
            "parameter": deck(documentType: "<!DOCTYPE p:sld [<!ENTITY % p \"<!ENTITY f 'x'>\"> %p;]>"),
            "laughs": deck(documentType: "<!DOCTYPE p:sld [\(laughs)]>", entity: "l5"),
            "flat": deck(documentType: "<!DOCTYPE p:sld [<!ENTITY f \"\(String(repeating: "x", count: 10_000))\">]>",
                         entity: "f;&f;&f;&f;&f;&f;&f;&f;&f;&f"),
        ]
        for (name, deck) in decks {
            #expect(throws: XMLScanError.documentType, "\(name)") { try facts(deck) }
        }

        // Without any declaration the parser says nothing, so this one shows that the refusal is ours. In every part.
        for name in ["[Content_Types].xml", "_rels/.rels", "ppt/presentation.xml", "ppt/slides/slide1.xml",
                     "ppt/slides/_rels/slide1.xml.rels", "ppt/slideLayouts/slideLayout1.xml",
                     "ppt/slideMasters/slideMaster1.xml", "ppt/theme/theme1.xml"] {
            var bare = Deck()
            bare[name] = bare[name].replacingOccurrences(of: "?>", with: "?><!DOCTYPE x>")
            #expect(throws: XMLScanError.documentType, "\(name)") { try facts(bare) }
            var system = Deck()
            system[name] = system[name].replacingOccurrences(of: "?>", with: "?>\n<!-- a --><!DOCTYPE x SYSTEM \"x\">")
            #expect(throws: XMLScanError.documentType, "\(name)") { try facts(system) }
        }

        // The same words where they are only words.
        var words = Deck()
        words["ppt/slides/slide1.xml"] = words.part("p:sld", """
            <!-- <!DOCTYPE x> --><?note <!DOCTYPE x> ?><a:t><![CDATA[<!ENTITY x "y">]]> &lt;!DOCTYPE x&gt;</a:t>\
            <a:latin typeface="Says > and ' too"/><a:cs typeface='"'/>
            """)
        #expect(try facts(words).fonts.isSuperset(of: ["Says > and ' too", "\""]))
    }

    @Test(arguments: [(String.Encoding.utf16LittleEndian, [UInt8]([0xFF, 0xFE])), (.utf16BigEndian, [0xFE, 0xFF]),
                      (.utf16LittleEndian, []), (.utf16BigEndian, []), (.utf8, [0xEF, 0xBB, 0xBF]), (.utf8, [])])
    func unicodePartsAreRead(encoding: String.Encoding, mark: [UInt8]) throws {
        let declared = encoding == .utf8 ? "UTF-8" : "UTF-16"
        var deck = Deck()
        let slide = deck.part("p:sld", deck.tree(Deck.text("<a:latin typeface=\"Żółć 游\"/>")))
            .replacingOccurrences(of: "UTF-8", with: declared)
        deck.parts["ppt/slides/slide1.xml"] = Data(mark) + (try #require(slide.data(using: encoding)))
        #expect(try facts(deck).fonts.contains("Żółć 游"))

        // And a document type in it is seen.
        let typed = slide.replacingOccurrences(of: "?>", with: "?><!DOCTYPE x>")
        deck.parts["ppt/slides/slide1.xml"] = Data(mark) + (try #require(typed.data(using: encoding)))
        #expect(throws: XMLScanError.documentType) { try facts(deck) }
    }

    @Test func otherEncodingsAreRefused() throws {
        // In UTF-7 "+ADw-" is "<": the parser would see a document type that no look at the bytes finds.
        let hidden = "<?xml version=\"1.0\" encoding=\"UTF-7\"?>+ADw-!DOCTYPE x+AD4-<a/>"
        let commented = "<?xml version=\"1.0\" encoding=\"UTF-7\"?><!-- +AC0ALQA+-<!DOCTYPE x> --><a/>"
        let latin = "<?xml version=\"1.0\" encoding = 'ISO-8859-1'?><a/>"
        let claimed = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><a/>"
        let cases = [hidden, commented, latin, claimed].map { Data($0.utf8) } + [
            Data([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x3C]), Data([0xFF, 0xFE, 0x3C, 0x00, 0x00]),
            Data("<a>\u{0}</a>".utf8),
        ]
        for (index, part) in cases.enumerated() {
            var deck = Deck()
            deck.parts["ppt/slides/slide1.xml"] = part
            #expect(throws: XMLScanError.encoding, "case \(index)") { try facts(deck) }
        }
        // A second declaration, or anything else before the first element, could choose an encoding too.
        for part in ["<?xml version=\"1.0\"?><?xml version=\"1.0\" encoding=\"UTF-7\"?><a/>",
                     " <?xml version=\"1.0\" encoding=\"UTF-7\"?><a/>", "Lo<a/>", "+ADw-a/+AD4-", ""] {
            var deck = Deck()
            deck["ppt/slides/slide1.xml"] = part
            #expect(throws: XMLScanError.malformed, "\(part)") { try facts(deck) }
        }
    }

    @Test func theShapeOfAPartIsLimited() throws {
        /// Reads a part by itself: the limits are the same for every part.
        func read(_ xml: String, _ limits: LibraryLimits = LibraryLimits()) throws {
            try XMLScan.read(Data(xml.utf8), limits: limits, tick: {}) { _, _ in }
        }
        func nested(_ depth: Int, _ leaf: String = "") -> String {
            String(repeating: "<a>", count: depth) + leaf + String(repeating: "</a>", count: depth)
        }
        try read(nested(256))
        try read(nested(255, "<b/>"))
        #expect(throws: XMLScanError.tooDeep) { try read(nested(257)) }
        #expect(throws: XMLScanError.tooDeep) { try read(nested(256, "<b/>")) }
        #expect(throws: XMLScanError.tooDeep) { try read(String(repeating: "<a>", count: 100_000)) }

        var limits = LibraryLimits()
        limits.xmlElements = 100
        try read("<a>" + String(repeating: "<b/>", count: 99) + "</a>", limits)
        #expect(throws: XMLScanError.tooManyElements) {
            try read("<a>" + String(repeating: "<b/>", count: 100) + "</a>", limits)
        }

        let attributes = { (count: Int) in "<a " + (0..<count).map { "n\($0)=\"\" " }.joined() + "/>" }
        try read(attributes(1_000))
        #expect(throws: XMLScanError.tooManyAttributes) { try read(attributes(1_001)) }
        // Without the check this one tag alone would take the parser several seconds.
        #expect(throws: XMLScanError.tooManyAttributes) { try read(attributes(100_000)) }

        // Declarations count while they are in scope: on the open elements and on the one being opened.
        let names = { (count: Int, first: Int) in
            (first..<first + count).map { "xmlns:n\($0)=\"u\"" }.joined(separator: " ")
        }
        try read("<a \(names(600, 0))><b \(names(400, 600))/><b \(names(400, 600))></b><b \(names(400, 600))/></a>")
        #expect(throws: XMLScanError.tooManyNamespaces) { try read("<a \(names(600, 0))><b \(names(401, 600))/></a>") }
        #expect(throws: XMLScanError.tooManyNamespaces) { try read("<a \(names(600, 0))><b \(names(400, 600))>"
            + "<c xmlns=\"u\"/></b></a>") }

        limits = LibraryLimits()
        limits.xmlAttributeBytes = 10
        try read("<a n=\"0123456789\"/>", limits)
        #expect(throws: XMLScanError.attributeTooLarge) { try read("<a n=\"01234567890\"/>", limits) }

        for broken in ["<a>", "<a></b>", "<a n=1/>", "<a n=\"<\"/>", "<a><!-- </a>", "<a><![CDATA[x</a>", "<a",
                       "<a n=\"x/>", "<a/><b/>", "<a>&undeclared;</a>", "< a/>"] {
            #expect(throws: XMLScanError.malformed, "\(broken)") { try read(broken) }
        }
    }

    @Test func partsAndAllPartsTogetherAreLimited() throws {
        var deck = Deck()
        deck["ppt/slides/slide1.xml"] = deck.part("p:sld", deck.tree(String(repeating: " ", count: 20_000)))
        // Every part of this deck is read, and each once.
        let total = deck.parts.values.reduce(0) { $0 + Int64($1.count) }
        let largest = Int64(deck.parts.values.map(\.count).max() ?? 0)

        var limits = LibraryLimits()
        limits.xmlTotalBytes = total
        limits.xmlPartBytes = largest
        #expect(try facts(deck, limits: limits).outline.slides.count == 1)

        limits.xmlTotalBytes = total - 1
        #expect(throws: XMLScanError.totalTooLarge) { try facts(deck, limits: limits) }
        limits.xmlTotalBytes = largest + 100 // each part fits, the sum does not
        #expect(throws: XMLScanError.totalTooLarge) { try facts(deck, limits: limits) }

        limits.xmlTotalBytes = total
        limits.xmlPartBytes = largest - 1
        #expect(throws: XMLScanError.partTooLarge) { try facts(deck, limits: limits) }

        limits = LibraryLimits()
        limits.relationships = 5
        #expect(throws: PPTXError.tooManyRelationships) { try facts(Deck(), limits: limits) }
    }

    // MARK: Broken decks

    @Test func decksThatAreNoneAreTold() throws {
        for name in ["[Content_Types].xml", "_rels/.rels", "ppt/presentation.xml"] {
            var deck = Deck()
            deck.parts[name] = nil
            let expected: PPTXError = name == "ppt/presentation.xml" ? .missingPart : .notPresentation
            #expect(throws: expected, "\(name)") { try facts(deck) }
        }
        var document = Deck()
        document["ppt/presentation.xml"] = document.part("p:document", "")
        #expect(throws: PPTXError.notPresentation) { try facts(document) }
        #expect(throws: ZipError.damaged) { try inFile(Data("not a zip".utf8)) { try ZipReader($0) } }
    }

    @Test func missingAndWrongPartsAreTold() throws {
        for name in ["ppt/slides/slide1.xml", "ppt/slideLayouts/slideLayout1.xml", "ppt/slideMasters/slideMaster1.xml",
                     "ppt/theme/theme1.xml"] {
            var deck = Deck()
            deck.parts[name] = nil
            #expect(throws: PPTXError.missingPart, "\(name)") { try facts(deck) }
        }
        var unlisted = Deck()
        unlisted["ppt/_rels/presentation.xml.rels"] = unlisted.relationships([])
        #expect(throws: PPTXError.missingPart) { try facts(unlisted) }

        var theme = Deck()
        theme["ppt/_rels/presentation.xml.rels"] = theme.relationships(
            [Relationship("rIdSlide0", "slide", "theme/theme1.xml")])
        #expect(throws: PPTXError.wrongPart) { try facts(theme) }
        var typed = Deck()
        typed["ppt/_rels/presentation.xml.rels"] = typed.relationships(
            [Relationship("rIdSlide0", "theme", "slides/slide1.xml")])
        #expect(throws: PPTXError.wrongPart) { try facts(typed) }

        var twice = Deck([Slide("slide1.xml"), Slide("slide2.xml")])
        twice["ppt/_rels/presentation.xml.rels"] = twice.relationships(
            [Relationship("rIdSlide0", "slide", "slides/slide1.xml"),
             Relationship("rIdSlide1", "slide", "slides/Slide1.xml")])
        #expect(throws: PPTXError.repeatedSlide) { try facts(twice) }
    }

    @Test func relationshipsInACircleEnd() throws {
        // The layout's master is the slide, whose "layout" is the layout again; the master's theme is the master.
        var deck = Deck()
        deck["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = deck.relationships(
            [Relationship("rId1", "slideMaster", "../slides/slide1.xml"),
             Relationship("rId2", "slideLayout", "slideLayout1.xml"),
             Relationship("rId3", "themeOverride", "slideLayout1.xml")])
        #expect(try facts(deck).outline.slides.count == 1)

        var master = Deck()
        master["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = master.relationships(
            [Relationship("rId2", "theme", "slideMaster1.xml"),
             Relationship("rId3", "slideMaster", "slideMaster1.xml")])
        #expect(try facts(master).fonts.isEmpty)

        var itself = Deck()
        itself["ppt/slides/_rels/slide1.xml.rels"] = itself.relationships(
            [Relationship("rIdLayout", "slideLayout", "slide1.xml"), Relationship("rId2", "slide", "slide1.xml")])
        #expect(try facts(itself).outline.slides.count == 1)
    }

    // MARK: Cancelling

    @Test func theTickEndsTheWork() async throws {
        let shapes = String(repeating: "<p:sp/>", count: 2_500)
        var deck = richDeck()
        deck["ppt/slideLayouts/slideLayout1.xml"] = deck.part("p:sldLayout", deck.tree(shapes))
        try inFile(deck.archive()) { url in
            let reader = try ZipReader(url)
            let calls = OSAllocatedUnfairLock(initialState: 0)
            _ = try PPTXInspector.facts(in: reader) { calls.withLock { $0 += 1 } }
            let total = calls.withLock { $0 }
            #expect(total > 30)
            for last in 1...total {
                var left = last
                #expect(throws: CancellationError.self, "call \(last) of \(total)") {
                    try PPTXInspector.facts(in: reader) {
                        left -= 1
                        if left == 0 { throw CancellationError() }
                    }
                }
            }
        }

        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("deck.pptx")
        try deck.archive().write(to: url)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PPTXInspector.outline(of: url)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    // MARK: Mutations

    /// Repeat a failure, or try another seed, with PRESENTER_PPTX_SEED=<number>.
    @Test func randomMutationsNeverTrapOrHang() throws {
        let seed = ProcessInfo.processInfo.environment["PRESENTER_PPTX_SEED"].flatMap { UInt64($0) } ?? 20_261_222
        var numbers = SeededNumbers(state: seed)
        let deck = richDeck()
        let names = deck.parts.keys.filter { $0.hasSuffix(".xml") || $0.hasSuffix(".rels") }.sorted()
        let values = ["", "0", "-1", "1", "9223372036854775807", "-9223372036854775808", "27273042316900", "rId1",
                      "rIdSlide0", "rIdSlide1", "rIdLayout", "rIdMedia", "../../../x", "..", "/", ".", "%", "%2e%2e",
                      "http://example.com", "slide1.xml", "../slides/slide1.xml", "../theme/theme1.xml",
                      "External", "+mn-lt", String(repeating: "../", count: 1_000)]
        let tokens = ["<!DOCTYPE a>", "<!ENTITY a \"b\">", "<", ">", "\"", "<a>", "</a>", "<a/>", "&a;", "&#0;",
                      "\u{0}", "<mc:AlternateContent>", "</mc:AlternateContent>", "<mc:Fallback/>", "<![CDATA[",
                      "<!--", "<?", "<?xml encoding=\"UTF-7\"?>", " r:id=\"rIdSlide0\"", "<p:grpSp>", "</p:pic>",
                      "<p:sldId/>"]
        var read = 0
        var refused = 0
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("deck.pptx")

        let time = try ContinuousClock().measure {
            for round in 0..<500 {
                var mutated = deck
                for _ in 0..<Int.random(in: 1...3, using: &numbers) {
                    let name = names.randomElement(using: &numbers) ?? ""
                    var text = mutated[name]
                    let choice = Int.random(in: 0..<6, using: &numbers)
                    if choice < 3 {
                        // Another value for one attribute: the XML stays good and the reading goes far.
                        let ranges = text.ranges(of: /="[^"]*"/)
                        guard let range = ranges.randomElement(using: &numbers) else { continue }
                        text.replaceSubrange(range, with: "=\"\(values.randomElement(using: &numbers) ?? "")\"")
                        mutated[name] = text
                    } else {
                        var bytes = [UInt8](mutated.parts[name] ?? Data())
                        let start = Int.random(in: 0...bytes.count, using: &numbers)
                        let end = min(bytes.count, start + Int.random(in: 0...200, using: &numbers))
                        switch choice {
                        case 3: bytes.removeSubrange(start..<end)
                        case 4: bytes.insert(contentsOf: bytes[start..<end], at: start)
                        default:
                            let token = tokens.randomElement(using: &numbers) ?? ""
                            let changed = Bool.random(using: &numbers) ? [UInt8.random(in: 0...255, using: &numbers)]
                                : Array(token.utf8)
                            bytes.insert(contentsOf: changed, at: start)
                        }
                        mutated.parts[name] = Data(bytes)
                    }
                }
                try mutated.archive(isDeflated: false).write(to: url)
                do {
                    _ = try PPTXInspector.facts(in: ZipReader(url))
                    read += 1
                } catch is XMLScanError {
                    refused += 1
                } catch is PPTXError {
                    refused += 1
                } catch {
                    Issue.record("seed \(seed), round \(round): \(error)")
                }
            }
        }
        #expect(time < .seconds(60), "seed \(seed)") // about a second on an idle Mac; this is for hangs
        #expect(read > 50, "seed \(seed)")
        #expect(refused > 50, "seed \(seed)")
    }
}
