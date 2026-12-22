import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation
import Testing

@testable import powerpoint_spike

/// Copied from `sdef "/Applications/Microsoft PowerPoint.app"` (16.114.1, 2026-12-22), not from the
/// tool's source. The fake app and the expected events are built from these.
enum Sdef {
    static let commands = [
        "run slide show": "sPPTRSsH",
        "go to next slide": "sPPTSnxS",
        "go to previous slide": "sPPTSpvS",
        "go to last slide": "sPPTSFlt",
        "go to slide": "sPPTDWGs",
        "exit slide show": "sPPTxSsw",
        "count": "corecnte",
        "get": "coregetd",
        "set": "coresetd",
        "save": "coresave",
    ]
    static let parameters = [
        "go to slide number": "#SLd", "count each": "kocl", "set to": "data", "save in": "kfil", "save as": "fltp",
    ]
    static let classes = [
        "presentation": "pptP", "slide": "pSLD", "slide show window": "pSSw", "document window": "pDWn",
        "place holder": "cD05",
    ]
    static let properties = [
        "Version": "vers",
        "slide show settings": "SSSt",
        "slideshow view": "PSSv",
        "view": "pVEW",
        "slide state": "SsTe",
        "current show position": "ScSp",
        "slide": "pSLD",
        "slide index": "SIdX",
        "slide number": "SldN",
        "print steps": "sPrS",
        "slide elapsed time": "SsEt",
        "presentation elapsed time": "sPet",
        "is full screen": "SWfs",
        "bounds": "pbnd",
        "show with presenter": "SwPR",
        "show type": "SwTy",
        "range type": "SRgT",
        "starting slide": "SSts",
        "ending slide": "SSes",
        "notes page": "sNsP",
        "placeholder type": "PHtY",
        "text frame": "TxTF",
        "text range": "TObj",
        "content": "pTdT",
    ]
    static let values = [
        "slide show range": "0x00d60002",
        "slide show range show all": "0x00d60001",
        "slide show range named slideshow": "0x00d60003",
        "slide show type speaker": "0x00d50001",
        "slide show type window": "0x00d50002",
        "slide show type kiosk": "0x00d50003",
        "slide show type presenter": "0x00d50005",
        "slide show state running": "0x00d30001",
        "slide show state paused": "0x00d30002",
        "slide show state black screen": "0x00d30003",
        "slide show state white screen": "0x00d30004",
        "slide show state done": "0x00d30005",
        "placeholder type body placeholder": "0x00db0002",
        "save as PNG": "0x00cc0018",
        "save as PDF": "0x00cc000e",
    ]

    static func property(_ name: String, of object: ObjectSpecifier) -> ObjectSpecifier {
        .property(properties[name]!, of: object)
    }
    static func element(_ name: String, _ index: Int, of object: ObjectSpecifier) -> ObjectSpecifier {
        .index(cls: classes[name]!, index, of: object)
    }

    static let presentation = element("presentation", 1, of: .application)
    static let settings = property("slide show settings", of: presentation)
    static let showWindow = element("slide show window", 1, of: .application)
    static let showView = property("slideshow view", of: showWindow)
    static let documentView = property("view", of: element("document window", 1, of: .application))
    static let currentSlide = property("slide", of: showView)

    static func placeHolder(_ index: Int, ofSlide slide: Int) -> ObjectSpecifier {
        element("place holder", index, of: property("notes page", of: element("slide", slide, of: presentation)))
    }

    static func event(
        _ name: String, _ command: String, direct: ObjectSpecifier, params: [String: AEValue] = [:]
    ) -> AppleEvent {
        let code = commands[command]!
        return AppleEvent(
            name: name, eventClass: String(code.prefix(4)), eventID: String(code.suffix(4)),
            direct: .object(direct), params: params)
    }

    static func get(_ name: String, of object: ObjectSpecifier) -> AppleEvent {
        event("get " + (name == "Version" ? "version" : name), "get", direct: property(name, of: object))
    }

    static func count(_ name: String, _ cls: String, of object: ObjectSpecifier) -> AppleEvent {
        event("count " + name, "count", direct: object, params: [parameters["count each"]!: .type(classes[cls]!)])
    }

    static func set(_ name: String, of object: ObjectSpecifier, to value: AEValue) -> AppleEvent {
        event("set " + name, "set", direct: property(name, of: object), params: [parameters["set to"]!: value])
    }
}

struct EventCase: CustomTestStringConvertible, Sendable {
    let built, expected: AppleEvent
    var testDescription: String { expected.name }
    init(_ built: AppleEvent, _ expected: AppleEvent) {
        self.built = built
        self.expected = expected
    }
}

private let exportFile = URL(filePath: "/tmp/out/export-1.pdf")

private let commandCases = [
    EventCase(PPT.runSlideShow, Sdef.event("run slide show", "run slide show", direct: Sdef.settings)),
    EventCase(PPT.goToNextSlide, Sdef.event("go to next slide", "go to next slide", direct: Sdef.showView)),
    EventCase(PPT.goToPreviousSlide, Sdef.event("go to previous slide", "go to previous slide", direct: Sdef.showView)),
    EventCase(PPT.goToLastSlide, Sdef.event("go to last slide", "go to last slide", direct: Sdef.showView)),
    EventCase(PPT.exitSlideShow, Sdef.event("exit slide show", "exit slide show", direct: Sdef.showView)),
    EventCase(
        PPT.goToSlide(4, in: PPT.showView),
        Sdef.event("go to slide", "go to slide", direct: Sdef.showView, params: ["#SLd": .int(4)])),
    EventCase(
        PPT.goToSlide(2, in: PPT.documentView),
        Sdef.event("go to slide", "go to slide", direct: Sdef.documentView, params: ["#SLd": .int(2)])),
    EventCase(
        PPT.save(to: exportFile, as: .png),
        Sdef.event(
            "save as PNG", "save", direct: Sdef.presentation,
            params: ["kfil": .file(exportFile), "fltp": .enumCode("0x00cc0018")])),
    EventCase(
        PPT.save(to: exportFile, as: .pdf),
        Sdef.event(
            "save as PDF", "save", direct: Sdef.presentation,
            params: ["kfil": .file(exportFile), "fltp": .enumCode("0x00cc000e")])),
]

private let readCases = [
    EventCase(PPT.version, Sdef.get("Version", of: .application)),
    EventCase(PPT.countPresentations, Sdef.count("presentations", "presentation", of: .application)),
    EventCase(PPT.countShowWindows, Sdef.count("slide show windows", "slide show window", of: .application)),
    EventCase(PPT.countSlides, Sdef.count("slides", "slide", of: Sdef.presentation)),
    EventCase(PPT.slideState, Sdef.get("slide state", of: Sdef.showView)),
    EventCase(PPT.currentShowPosition, Sdef.get("current show position", of: Sdef.showView)),
    EventCase(PPT.slideIndex, Sdef.get("slide index", of: Sdef.currentSlide)),
    EventCase(PPT.slideNumber, Sdef.get("slide number", of: Sdef.currentSlide)),
    EventCase(PPT.printSteps, Sdef.get("print steps", of: Sdef.currentSlide)),
    EventCase(PPT.slideElapsedTime, Sdef.get("slide elapsed time", of: Sdef.showView)),
    EventCase(PPT.presentationElapsedTime, Sdef.get("presentation elapsed time", of: Sdef.showView)),
    EventCase(PPT.isFullScreen, Sdef.get("is full screen", of: Sdef.showWindow)),
    EventCase(PPT.showWithPresenter, Sdef.get("show with presenter", of: Sdef.settings)),
    EventCase(PPT.showType, Sdef.get("show type", of: Sdef.settings)),
    EventCase(PPT.rangeType, Sdef.get("range type", of: Sdef.settings)),
    EventCase(PPT.startingSlide, Sdef.get("starting slide", of: Sdef.settings)),
    EventCase(PPT.endingSlide, Sdef.get("ending slide", of: Sdef.settings)),
    EventCase(
        PPT.countPlaceHolders(slide: 3),
        Sdef.count(
            "place holders", "place holder",
            of: Sdef.property("notes page", of: Sdef.element("slide", 3, of: Sdef.presentation)))),
    EventCase(PPT.placeholderType(2, slide: 3), Sdef.get("placeholder type", of: Sdef.placeHolder(2, ofSlide: 3))),
    EventCase(
        PPT.placeholderText(2, slide: 3),
        Sdef.get(
            "content",
            of: Sdef.property("text range", of: Sdef.property("text frame", of: Sdef.placeHolder(2, ofSlide: 3))))),
]

@Test(arguments: commandCases) func commandMatchesTheSdef(_ sample: EventCase) {
    #expect(sample.built == sample.expected)
}

@Test(arguments: readCases) func readMatchesTheSdef(_ sample: EventCase) {
    #expect(sample.built == sample.expected)
}

@Test(arguments: [ShowType.speaker, .window, .kiosk])
func showSetupSetsTheRangeAndTurnsPresenterViewOff(_ type: ShowType) {
    #expect(
        PPT.showSetup(from: 2, to: 6, type: type) == [
            Sdef.set("range type", of: Sdef.settings, to: .enumCode("0x00d60002")),
            Sdef.set("starting slide", of: Sdef.settings, to: .int(2)),
            Sdef.set("ending slide", of: Sdef.settings, to: .int(6)),
            Sdef.set("show with presenter", of: Sdef.settings, to: .bool(false)),
            Sdef.set("show type", of: Sdef.settings, to: .enumCode(Sdef.values["slide show type \(type.rawValue)"]!)),
        ])
}

@Test func windowBoundsAreLeftTopRightBottom() {
    #expect(
        PPT.setShowWindowBounds(CGRect(x: 1440, y: -100, width: 1920, height: 1080))
            == Sdef.set(
                "bounds", of: Sdef.showWindow, to: .list([.int(1440), .int(-100), .int(3360), .int(980)])))
}

@Test func enumerationNamesMatchTheSdef() {
    func named(_ prefix: String, _ names: [String: String]) {
        for (code, name) in names { #expect(Sdef.values["\(prefix) \(name)"] == code) }
    }
    named("slide show state", PPT.stateNames)
    named("slide show type", PPT.showTypeNames)
    #expect(PPT.stateNames.count == 5)
    #expect(PPT.showTypeNames.count == 4)
    #expect(PPT.rangeTypeNames[Sdef.values["slide show range"]!] == "slide range")
    #expect(PPT.rangeTypeNames[Sdef.values["slide show range show all"]!] == "show all")
    #expect(PPT.rangeTypeNames[Sdef.values["slide show range named slideshow"]!] == "named slideshow")
    #expect(PPT.bodyPlaceholder == Sdef.values["placeholder type body placeholder"])
    #expect(ExportFormat.png.code == Sdef.values["save as PNG"])
    #expect(ExportFormat.pdf.code == Sdef.values["save as PDF"])
}
