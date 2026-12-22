import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

/// Which object a command is addressed to. Neither `show next` nor `show previous` declares a direct
/// parameter, and both the document and the application respond to them.
public enum Via: String, Sendable, CaseIterable {
    case document, application
}

public enum ExportFormat: String, Sendable, CaseIterable {
    case png, pdf
}

/// Every Apple Event the tool sends to Keynote. Codes are from Keynote 14.5's sdef and
/// `CocoaStandard.sdef`; `rtyp` is the Apple Event Manager's "requested type" keyword.
public enum Keynote {
    public static let bundleIdentifier = "com.apple.iWork.Keynote"

    // MARK: Objects

    static let document = ObjectSpecifier.index(cls: "docu", 1, of: .application)
    static let currentSlide = ObjectSpecifier.property("crsl", of: document)

    static func slide(_ number: Int) -> ObjectSpecifier {
        .index(cls: "KnSd", number, of: document)
    }

    // MARK: Reads

    public static let version = AppleEvent.get(.property("vers", of: .application), name: "read version")
    public static let documentCount = count("read document count", of: .application, cls: "docu")
    public static let slideCount = count("read slide count", of: document, cls: "KnSd")
    public static let documentName = read("read document name", "pnam", of: document)
    public static let slideNumber = read("read slide number", "KSdN", of: currentSlide)
    public static let currentSlideSkipped = read("read current slide skipped", "Kskp", of: currentSlide)
    public static let playing = read("read playing", "Plng", of: .application)
    public static let switcherVisible = read("read slide switcher visible", "Ssvs", of: .application)
    public static let frozen = read("read frozen", "Frzn", of: .application)
    public static let autoPlay = read("read auto play", "aupy", of: document)
    public static let autoLoop = read("read auto loop", "aulp", of: document)
    public static let autoRestart = read("read auto restart", "aust", of: document)

    public static func skipped(slide number: Int) -> AppleEvent {
        read("read skipped", "Kskp", of: slide(number))
    }

    /// Asks for plain text, not the rich text object.
    public static func notes(slide number: Int) -> AppleEvent {
        var event = read("read presenter notes", "ksnt", of: slide(number))
        event.params["rtyp"] = .type("utxt")
        return event
    }

    // MARK: Commands

    public static func start(from number: Int) -> AppleEvent {
        command("start", "KnstplaY", direct: document, params: ["kfro": .object(slide(number))])
    }

    public static func stop(via: Via) -> AppleEvent {
        switch via {
        case .document: command("stop", "KnststoP", direct: document)
        case .application: command("stop slideshow (application)", "KntcstoT")
        }
    }

    public static func showNext(via: Via) -> AppleEvent {
        addressed("show next", "KntcsteF", via: via)
    }

    public static func showPrevious(via: Via) -> AppleEvent {
        addressed("show previous", "KntcsteB", via: via)
    }

    /// The hidden `show` command, which jumps to a slide.
    public static func show(slide number: Int) -> AppleEvent {
        command("show", "KntcKjmp", direct: slide(number))
    }

    public static let showSwitcher = command("show slide switcher", "Kntcsssl", direct: document)
    public static let switcherForward = command("move slide switcher forward", "Kntcmssf", direct: document)
    public static let switcherBackward = command("move slide switcher backward", "Kntcmssb", direct: document)
    public static let acceptSwitcher = command("accept slide switcher", "Kntcassw", direct: document)
    public static let cancelSwitcher = command("cancel slide switcher", "Kntccssw", direct: document)

    public static func setFrozen(_ frozen: Bool) -> AppleEvent {
        AppleEvent(
            name: "set frozen", eventClass: "core", eventID: "setd",
            direct: .object(.property("Frzn", of: .application)), params: ["data": .bool(frozen)])
    }

    /// Skipped slides are included so that image or page N is slide N.
    public static func export(to destination: URL, format: ExportFormat, allStages: Bool) -> AppleEvent {
        var options: [String: AEValue] = ["Kxps": .bool(true)]
        if format == .png { options["Kxif"] = .enumCode("Kifp") }
        if allStages { options["Kxpa"] = .bool(true) }
        return command(
            "export \(format.rawValue)", "Knstexpo", direct: document,
            params: [
                "kfil": .file(destination),
                "exft": .enumCode(format == .png ? "Kimg" : "Kpdf"),
                "expr": .record(options),
            ])
    }

    // MARK: Building

    private static func command(
        _ name: String, _ code: String, direct: ObjectSpecifier? = nil, params: [String: AEValue] = [:]
    ) -> AppleEvent {
        AppleEvent(
            name: name, eventClass: String(code.prefix(4)), eventID: String(code.suffix(4)),
            direct: direct.map { .object($0) }, params: params)
    }

    private static func addressed(_ name: String, _ code: String, via: Via) -> AppleEvent {
        switch via {
        case .document: command(name, code, direct: document)
        case .application: command("\(name) (application)", code)
        }
    }

    private static func read(_ name: String, _ property: String, of object: ObjectSpecifier) -> AppleEvent {
        .get(.property(property, of: object), name: name)
    }

    private static func count(_ name: String, of container: ObjectSpecifier, cls: String) -> AppleEvent {
        AppleEvent(
            name: name, eventClass: "core", eventID: "cnte",
            direct: .object(container), params: ["kocl": .type(cls)])
    }
}
