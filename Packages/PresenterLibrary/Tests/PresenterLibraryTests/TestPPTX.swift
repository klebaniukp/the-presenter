import Foundation
@testable import PresenterLibrary

/// Decks for tests, as parts by name that a test may change, written with `TestZip`. As made, it is a deck that the
/// inspector reads: the slides in the given order, one layout, one master and one theme.
struct TestPPTX {
    struct Relationship {
        var id: String
        var type: String // the last step of the address, such as "video"
        var target: String
        var mode: String?

        init(_ id: String, _ type: String, _ target: String, mode: String? = nil) {
            self.id = id
            self.type = type
            self.target = target
            self.mode = mode
        }

        static func external(_ id: String, _ type: String, _ target: String = "file:///Elsewhere/file") -> Self {
            Self(id, type, target, mode: "External")
        }
    }

    struct Slide {
        var file: String
        var shapes: String
        var relationships: [Relationship]
        var attributes: String // of the root element

        init(_ file: String, shapes: String = "", relationships: [Relationship] = [], attributes: String = "") {
            self.file = file
            self.shapes = shapes
            self.relationships = relationships
            self.attributes = attributes
        }
    }

    static let width = 12_192_000
    static let height = 6_858_000

    var parts: [String: Data] = [:]
    let isStrict: Bool

    init(_ slides: [Slide] = [Slide("slide1.xml")], isStrict: Bool = false, presentation: String = "") {
        self.isStrict = isStrict
        self["[Content_Types].xml"] = Self.contentTypes()
        self["_rels/.rels"] = relationships([Relationship("rId1", "officeDocument", "ppt/presentation.xml")])

        let ids = slides.indices.map { "<p:sldId id=\"\(256 + $0)\" r:id=\"rIdSlide\($0)\"/>" }.joined()
        self["ppt/presentation.xml"] = part("p:presentation", """
            <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rIdMaster"/></p:sldMasterIdLst>
            <p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx="\(Self.width)" cy="\(Self.height)"/>\(presentation)
            """)
        self["ppt/_rels/presentation.xml.rels"] = relationships(
            [Relationship("rIdMaster", "slideMaster", "slideMasters/slideMaster1.xml"),
             Relationship("rIdTheme", "theme", "theme/theme1.xml")]
                + slides.enumerated().map { Relationship("rIdSlide\($0)", "slide", "slides/\($1.file)") })

        for slide in slides {
            self["ppt/slides/\(slide.file)"] = part("p:sld", tree(slide.shapes), attributes: slide.attributes)
            self["ppt/slides/_rels/\(slide.file).rels"] = relationships(
                [Relationship("rIdLayout", "slideLayout", "../slideLayouts/slideLayout1.xml")] + slide.relationships)
        }
        self["ppt/slideLayouts/slideLayout1.xml"] = part("p:sldLayout", tree(""))
        self["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = relationships(
            [Relationship("rId1", "slideMaster", "../slideMasters/slideMaster1.xml")])
        self["ppt/slideMasters/slideMaster1.xml"] = part("p:sldMaster", tree(""))
        self["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = relationships(
            [Relationship("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
             Relationship("rId2", "theme", "../theme/theme1.xml")])
        self["ppt/theme/theme1.xml"] = theme(major: "Major Latin", minor: "Minor Latin")
    }

    /// The text of a part, "" if there is none.
    subscript(name: String) -> String {
        get { String(decoding: parts[name] ?? Data(), as: UTF8.self) }
        set { parts[name] = Data(newValue.utf8) }
    }

    /// The archive, its entries in the order of their names.
    func archive(isDeflated: Bool = true) -> Data {
        TestZip(parts.sorted { $0.key < $1.key }.map { TestZip.Entry($0.key, $0.value, isDeflated: isDeflated) }).data
    }

    // MARK: Parts

    static func contentTypes(main: String = "openxmlformats-officedocument.presentationml.presentation") -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.\(main).main+xml"/>
        </Types>
        """
    }

    var namespaces: String {
        let base = isStrict ? "http://purl.oclc.org/ooxml/" : "http://schemas.openxmlformats.org/"
        let year = isStrict ? "" : "2006/"
        return """
            xmlns:a="\(base)drawingml/\(year)main" xmlns:p="\(base)presentationml/\(year)main" \
            xmlns:r="\(base)officeDocument/\(year)relationships" \
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
            xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main"
            """
    }

    func part(_ root: String, _ content: String, attributes: String = "") -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\r\n"
            + "<\(root) \(namespaces) \(attributes)>\(content)</\(root)>"
    }

    func relationships(_ list: [Relationship]) -> String {
        let base = isStrict ? "http://purl.oclc.org/ooxml/officeDocument/relationships/"
            : "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        let lines = list.map {
            let type = $0.type == "media" ? "http://schemas.microsoft.com/office/2007/relationships/media"
                : base + $0.type
            let mode = $0.mode.map { " TargetMode=\"\($0)\"" } ?? ""
            return "<Relationship Id=\"\($0.id)\" Type=\"\(type)\" Target=\"\($0.target)\"\(mode)/>"
        }
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(lines.joined())\
            </Relationships>
            """
    }

    /// A shape tree as PowerPoint writes it: its own transform is all zeros.
    func tree(_ shapes: String) -> String {
        """
        <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/>\
        <a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\(shapes)\
        </p:spTree></p:cSld>
        """
    }

    func theme(major: String, minor: String) -> String {
        part("a:theme", """
            <a:themeElements><a:fontScheme name="Fonts">
            <a:majorFont><a:latin typeface="\(major)"/><a:ea typeface=""/><a:cs typeface=""/>\
            <a:font script="Jpan" typeface="Script Only"/></a:majorFont>
            <a:minorFont><a:latin typeface="\(minor)"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont>
            </a:fontScheme></a:themeElements>
            """)
    }

    // MARK: Shapes

    static func xfrm(_ x: Int, _ y: Int, _ width: Int, _ height: Int, attributes: String = "") -> String {
        "<a:xfrm \(attributes)><a:off x=\"\(x)\" y=\"\(y)\"/><a:ext cx=\"\(width)\" cy=\"\(height)\"/></a:xfrm>"
    }

    /// A picture with a video, as PowerPoint writes it: `a:videoFile` and `p14:media` name the same file.
    static func video(media: String? = "rIdMedia", link: String? = "rIdVideo",
                      xfrm: String = TestPPTX.xfrm(0, 0, TestPPTX.width / 2, TestPPTX.height / 2),
                      element: String = "videoFile") -> String {
        let file = link.map { "<a:\(element) r:link=\"\($0)\"/>" } ?? ""
        let embedded = media.map {
            "<p:extLst><p:ext uri=\"{DAA4B4D4}\"><p14:media r:embed=\"\($0)\"/></p:ext></p:extLst>"
        } ?? ""
        return """
            <p:pic><p:nvPicPr><p:cNvPr id="4" name="video"/><p:nvPr>\(file)\(embedded)</p:nvPr></p:nvPicPr>\
            <p:blipFill><a:blip r:embed="rIdPoster"/></p:blipFill><p:spPr>\(xfrm)\
            <a:extLst><a:ext uri="{909E8E84}"/></a:extLst></p:spPr></p:pic>
            """
    }

    /// The two relationships of an embedded video.
    static func videoRelationships(_ target: String = "../media/movie.mp4", media: String = "rIdMedia",
                                   link: String = "rIdVideo") -> [Relationship] {
        [Relationship(media, "media", target), Relationship(link, "video", target)]
    }

    static func group(_ content: String, offset: (Int, Int), size: (Int, Int), childOffset: (Int, Int),
                      childSize: (Int, Int), attributes: String = "") -> String {
        """
        <p:grpSp><p:nvGrpSpPr/><p:grpSpPr><a:xfrm \(attributes)><a:off x="\(offset.0)" y="\(offset.1)"/>\
        <a:ext cx="\(size.0)" cy="\(size.1)"/><a:chOff x="\(childOffset.0)" y="\(childOffset.1)"/>\
        <a:chExt cx="\(childSize.0)" cy="\(childSize.1)"/></a:xfrm></p:grpSpPr>\(content)</p:grpSp>
        """
    }

    /// A text shape with one run whose properties hold `fonts`.
    static func text(_ fonts: String) -> String {
        "<p:sp><p:txBody><a:p><a:r><a:rPr lang=\"en-US\">\(fonts)</a:rPr><a:t>Text</a:t></a:r></a:p></p:txBody></p:sp>"
    }
}
