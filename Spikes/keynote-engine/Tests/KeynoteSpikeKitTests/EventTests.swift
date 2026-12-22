import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation
import Testing

@testable import KeynoteSpikeKit

/// Names and codes copied from this Mac's dictionaries (Keynote 14.5 `sdef`, `CocoaStandard.sdef`).
/// Written out again here on purpose: the tool's codes are checked against this table.
private let sdef = (
    // classes
    document: "docu", slide: "KnSd",
    // properties
    name: "pnam", version: "vers", currentSlide: "crsl", slideNumber: "KSdN", skipped: "Kskp",
    presenterNotes: "ksnt", playing: "Plng", switcherVisible: "Ssvs", frozen: "Frzn",
    autoPlay: "aupy", autoLoop: "aulp", autoRestart: "aust",
    // commands
    get: ("core", "getd"), set: ("core", "setd"), count: ("core", "cnte"),
    start: ("Knst", "plaY"), stop: ("Knst", "stoP"), export: ("Knst", "expo"),
    showNext: ("Kntc", "steF"), showPrevious: ("Kntc", "steB"), show: ("Kntc", "Kjmp"),
    stopSlideshow: ("Kntc", "stoT"), showSwitcher: ("Kntc", "sssl"), forward: ("Kntc", "mssf"),
    backward: ("Kntc", "mssb"), accept: ("Kntc", "assw"), cancel: ("Kntc", "cssw"),
    // parameters
    from: "kfro", to: "kfil", exportAs: "exft", withProperties: "expr", countEach: "kocl", setTo: "data",
    // export
    slideImages: "Kimg", pdf: "Kpdf", png: "Kifp", imageFormat: "Kxif", skippedSlides: "Kxps", allStages: "Kxpa"
)
/// Not in an sdef: the Apple Event Manager's `keyAERequestedType` and `typeUnicodeText`.
private let requestedType = "rtyp", unicodeText = "utxt"

private let document = ObjectSpecifier.index(cls: sdef.document, 1, of: .application)
private let slide3 = ObjectSpecifier.index(cls: sdef.slide, 3, of: document)
private let currentSlide = ObjectSpecifier.property(sdef.currentSlide, of: document)

private func command(
    _ name: String, _ code: (String, String), _ direct: ObjectSpecifier? = nil, _ params: [String: AEValue] = [:]
) -> AppleEvent {
    AppleEvent(
        name: name, eventClass: code.0, eventID: code.1, direct: direct.map { .object($0) }, params: params)
}

private func read(_ name: String, _ property: String, _ object: ObjectSpecifier) -> AppleEvent {
    command(name, sdef.get, .property(property, of: object))
}

private let destination = URL(filePath: "/nowhere/out")

@Test("Every event is built from the dictionary's codes", arguments: [
    (Keynote.version, read("read version", sdef.version, .application)),
    (Keynote.documentCount, command(
        "read document count", sdef.count, .application, [sdef.countEach: .type(sdef.document)])),
    (Keynote.slideCount, command("read slide count", sdef.count, document, [sdef.countEach: .type(sdef.slide)])),
    (Keynote.documentName, read("read document name", sdef.name, document)),
    (Keynote.slideNumber, read("read slide number", sdef.slideNumber, currentSlide)),
    (Keynote.currentSlideSkipped, read("read current slide skipped", sdef.skipped, currentSlide)),
    (Keynote.skipped(slide: 3), read("read skipped", sdef.skipped, slide3)),
    (Keynote.playing, read("read playing", sdef.playing, .application)),
    (Keynote.switcherVisible, read("read slide switcher visible", sdef.switcherVisible, .application)),
    (Keynote.frozen, read("read frozen", sdef.frozen, .application)),
    (Keynote.autoPlay, read("read auto play", sdef.autoPlay, document)),
    (Keynote.autoLoop, read("read auto loop", sdef.autoLoop, document)),
    (Keynote.autoRestart, read("read auto restart", sdef.autoRestart, document)),
    (Keynote.notes(slide: 3), command(
        "read presenter notes", sdef.get, .property(sdef.presenterNotes, of: slide3),
        [requestedType: .type(unicodeText)])),
    (Keynote.start(from: 3), command("start", sdef.start, document, [sdef.from: .object(slide3)])),
    (Keynote.stop(via: .document), command("stop", sdef.stop, document)),
    (Keynote.stop(via: .application), command("stop slideshow (application)", sdef.stopSlideshow)),
    (Keynote.showNext(via: .document), command("show next", sdef.showNext, document)),
    (Keynote.showNext(via: .application), command("show next (application)", sdef.showNext)),
    (Keynote.showPrevious(via: .document), command("show previous", sdef.showPrevious, document)),
    (Keynote.showPrevious(via: .application), command("show previous (application)", sdef.showPrevious)),
    (Keynote.show(slide: 3), command("show", sdef.show, slide3)),
    (Keynote.showSwitcher, command("show slide switcher", sdef.showSwitcher, document)),
    (Keynote.switcherForward, command("move slide switcher forward", sdef.forward, document)),
    (Keynote.switcherBackward, command("move slide switcher backward", sdef.backward, document)),
    (Keynote.acceptSwitcher, command("accept slide switcher", sdef.accept, document)),
    (Keynote.cancelSwitcher, command("cancel slide switcher", sdef.cancel, document)),
    (Keynote.setFrozen(true), command(
        "set frozen", sdef.set, .property(sdef.frozen, of: .application), [sdef.setTo: .bool(true)])),
    (Keynote.export(to: destination, format: .png, allStages: false), command(
        "export png", sdef.export, document, [
            sdef.to: .file(destination), sdef.exportAs: .enumCode(sdef.slideImages),
            sdef.withProperties: .record([sdef.skippedSlides: .bool(true), sdef.imageFormat: .enumCode(sdef.png)]),
        ])),
    (Keynote.export(to: destination, format: .pdf, allStages: true), command(
        "export pdf", sdef.export, document, [
            sdef.to: .file(destination), sdef.exportAs: .enumCode(sdef.pdf),
            sdef.withProperties: .record([sdef.skippedSlides: .bool(true), sdef.allStages: .bool(true)]),
        ])),
])
func eventMatchesTheDictionary(built: AppleEvent, expected: AppleEvent) {
    #expect(built == expected)
}
