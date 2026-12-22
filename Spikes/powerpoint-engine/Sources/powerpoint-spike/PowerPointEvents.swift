import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

let powerPointBundleIdentifier = "com.microsoft.Powerpoint"

/// Every Apple Event the tool sends. Names and codes are PowerPoint 16.114.1's sdef; the tests check
/// them against their own copy of it.
enum PPT {
    // Classes
    static let presentationClass = "pptP"
    static let slideClass = "pSLD"
    static let showWindowClass = "pSSw"
    static let documentWindowClass = "pDWn"
    static let placeHolderClass = "cD05"

    // Objects. `open` refuses to add a second document, so presentation 1 is the deck under test.
    static let presentation = ObjectSpecifier.index(cls: presentationClass, 1, of: .application)
    static let showSettings = ObjectSpecifier.property("SSSt", of: presentation)
    static let showWindow = ObjectSpecifier.index(cls: showWindowClass, 1, of: .application)
    static let showView = ObjectSpecifier.property("PSSv", of: showWindow)
    static let documentView = ObjectSpecifier.property(
        "pVEW", of: .index(cls: documentWindowClass, 1, of: .application))

    static func slide(_ number: Int) -> ObjectSpecifier {
        .index(cls: slideClass, number, of: presentation)
    }

    static func notesPage(_ number: Int) -> ObjectSpecifier {
        .property("sNsP", of: slide(number))
    }

    static func placeHolder(_ index: Int, ofSlide number: Int) -> ObjectSpecifier {
        .index(cls: placeHolderClass, index, of: notesPage(number))
    }

    // Enumeration values
    static let rangeTypeSlideRange = "0x00d60002"
    static let bodyPlaceholder = "0x00db0002"
    static let stateDone = "0x00d30005"
    static let stateNames = [
        "0x00d30001": "running", "0x00d30002": "paused", "0x00d30003": "black screen",
        "0x00d30004": "white screen", stateDone: "done",
    ]
    static let rangeTypeNames = [
        "0x00d60001": "show all", rangeTypeSlideRange: "slide range", "0x00d60003": "named slideshow",
    ]
    static let showTypeNames = [
        "0x00d50001": "speaker", "0x00d50002": "window", "0x00d50003": "kiosk", "0x00d50005": "presenter",
    ]

    // Reads
    private static func get(_ name: String, _ code: String, of object: ObjectSpecifier) -> AppleEvent {
        .get(.property(code, of: object), name: "get " + name)
    }

    private static func count(_ name: String, _ cls: String, of container: ObjectSpecifier) -> AppleEvent {
        AppleEvent(
            name: "count " + name, eventClass: "core", eventID: "cnte",
            direct: .object(container), params: ["kocl": .type(cls)])
    }

    static let version = get("version", "vers", of: .application)
    static let countPresentations = count("presentations", presentationClass, of: .application)
    static let countShowWindows = count("slide show windows", showWindowClass, of: .application)
    static let countSlides = count("slides", slideClass, of: presentation)

    static let slideState = get("slide state", "SsTe", of: showView)
    static let currentShowPosition = get("current show position", "ScSp", of: showView)
    static let currentSlide = ObjectSpecifier.property("pSLD", of: showView)
    static let slideIndex = get("slide index", "SIdX", of: currentSlide)
    static let slideNumber = get("slide number", "SldN", of: currentSlide)
    static let printSteps = get("print steps", "sPrS", of: currentSlide)
    static let slideElapsedTime = get("slide elapsed time", "SsEt", of: showView)
    static let presentationElapsedTime = get("presentation elapsed time", "sPet", of: showView)
    static let isFullScreen = get("is full screen", "SWfs", of: showWindow)

    static let showWithPresenter = get("show with presenter", "SwPR", of: showSettings)
    static let showType = get("show type", "SwTy", of: showSettings)
    static let rangeType = get("range type", "SRgT", of: showSettings)
    static let startingSlide = get("starting slide", "SSts", of: showSettings)
    static let endingSlide = get("ending slide", "SSes", of: showSettings)

    static func countPlaceHolders(slide number: Int) -> AppleEvent {
        count("place holders", placeHolderClass, of: notesPage(number))
    }

    static func placeholderType(_ index: Int, slide number: Int) -> AppleEvent {
        get("placeholder type", "PHtY", of: placeHolder(index, ofSlide: number))
    }

    static func placeholderText(_ index: Int, slide number: Int) -> AppleEvent {
        let textFrame = ObjectSpecifier.property("TxTF", of: placeHolder(index, ofSlide: number))
        return get("content", "pTdT", of: .property("TObj", of: textFrame))
    }

    // Writes
    private static func set(
        _ name: String, _ code: String, of object: ObjectSpecifier, to value: AEValue
    ) -> AppleEvent {
        AppleEvent(
            name: "set " + name, eventClass: "core", eventID: "setd",
            direct: .object(.property(code, of: object)), params: ["data": value])
    }

    /// Range type, both ends of the range, presenter view off and the show type, in that order.
    static func showSetup(from: Int, to: Int, type: ShowType) -> [AppleEvent] {
        [
            set("range type", "SRgT", of: showSettings, to: .enumCode(rangeTypeSlideRange)),
            set("starting slide", "SSts", of: showSettings, to: .int(from)),
            set("ending slide", "SSes", of: showSettings, to: .int(to)),
            set("show with presenter", "SwPR", of: showSettings, to: .bool(false)),
            set("show type", "SwTy", of: showSettings, to: .enumCode(type.code)),
        ]
    }

    static func setShowWindowBounds(_ bounds: CGRect) -> AppleEvent {
        // A rectangle is left, top, right, bottom.
        let edges = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY]
        return set("bounds", "pbnd", of: showWindow, to: .list(edges.map { .int(Int($0.rounded())) }))
    }

    // Commands
    private static func command(
        _ name: String, _ code: String, direct: ObjectSpecifier, params: [String: AEValue] = [:]
    ) -> AppleEvent {
        AppleEvent(
            name: name, eventClass: String(code.prefix(4)), eventID: String(code.suffix(4)),
            direct: .object(direct), params: params)
    }

    static let runSlideShow = command("run slide show", "sPPTRSsH", direct: showSettings)
    static let goToNextSlide = command("go to next slide", "sPPTSnxS", direct: showView)
    static let goToPreviousSlide = command("go to previous slide", "sPPTSpvS", direct: showView)
    static let goToLastSlide = command("go to last slide", "sPPTSFlt", direct: showView)
    static let exitSlideShow = command("exit slide show", "sPPTxSsw", direct: showView)

    static func goToSlide(_ number: Int, in view: ObjectSpecifier) -> AppleEvent {
        command("go to slide", "sPPTDWGs", direct: view, params: ["#SLd": .int(number)])
    }

    static func save(to file: URL, as format: ExportFormat) -> AppleEvent {
        AppleEvent(
            name: "save as \(format.rawValue.uppercased())", eventClass: "core", eventID: "save",
            direct: .object(presentation), params: ["kfil": .file(file), "fltp": .enumCode(format.code)])
    }
}

enum ShowType: String, CaseIterable {
    case speaker, window, kiosk

    var code: String {
        switch self {
        case .speaker: "0x00d50001"
        case .window: "0x00d50002"
        case .kiosk: "0x00d50003"
        }
    }
}

enum ExportFormat: String, CaseIterable {
    case png, pdf

    var code: String {
        switch self {
        case .png: "0x00cc0018"
        case .pdf: "0x00cc000e"
        }
    }
}
