import Foundation

struct SlideClicks: Equatable {
    /// 1-based, in the order of the presentation, hidden slides included.
    let number: Int
    /// Effects in the main sequence that wait for a click. "With previous", "after previous" and
    /// effects triggered by clicking a shape do not move the show on Next, so they are not counted.
    let clicks: Int
    let hidden: Bool
}

struct ClickCountError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum ClickCounter {
    /// Unpacks the XML of a .pptx into a temporary folder, counts and removes it again.
    static func count(deck: URL) throws -> [SlideClicks] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "powerpoint-spike-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // bsdtar reads zip files and takes the archive name literally, unlike unzip.
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = [
            "-xf", deck.path(percentEncoded: false), "-C", folder.path(percentEncoded: false),
            "--include=*.xml", "--include=*.rels",
        ]
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else {
            throw ClickCountError(message: "\(deck.lastPathComponent) is not a readable .pptx")
        }
        return try count(package: folder)
    }

    /// - Parameter package: an unpacked presentation, the folder that holds `ppt/`.
    static func count(package: URL) throws -> [SlideClicks] {
        let ppt = package.appending(path: "ppt")
        let presentation = try root(ppt.appending(path: "presentation.xml"))
        let relationships = try root(ppt.appending(path: "_rels/presentation.xml.rels"))

        var targets: [String: String] = [:]
        for relationship in children(relationships) {
            if let id = attribute(relationship, "Id"), let target = attribute(relationship, "Target") {
                targets[id] = target
            }
        }
        let list = children(presentation).first { $0.localName == "sldIdLst" }
        let slideIDs = list.map(children)?.filter { $0.localName == "sldId" } ?? []

        return try slideIDs.enumerated().map { index, entry in
            // `id` is the slide's own number; the prefixed `r:id` names the part.
            let reference = entry.attributes?.first { $0.localName == "id" && $0.name != "id" }?.stringValue
            guard let reference, let target = targets[reference] else {
                throw ClickCountError(message: "slide \(index + 1) has no part in presentation.xml.rels")
            }
            let part = target.hasPrefix("/")
                ? package.appending(path: String(target.dropFirst())) : ppt.appending(path: target)
            let slide = try root(part)
            let show = attribute(slide, "show")
            return SlideClicks(
                number: index + 1, clicks: clickEffects(slide), hidden: show == "0" || show == "false")
        }
    }

    private static func root(_ file: URL) throws -> XMLElement {
        guard let data = try? Data(contentsOf: file) else {
            throw ClickCountError(message: "missing part: \(file.lastPathComponent)")
        }
        guard let root = try? XMLDocument(data: data).rootElement() else {
            throw ClickCountError(message: "not XML: \(file.lastPathComponent)")
        }
        return root
    }

    private static func children(_ element: XMLElement) -> [XMLElement] {
        (element.children ?? []).compactMap { $0 as? XMLElement }
    }

    private static func attribute(_ element: XMLElement, _ name: String) -> String? {
        element.attribute(forName: name)?.stringValue
    }

    private static func clickEffects(_ slide: XMLElement) -> Int {
        var count = 0
        var rest: [(element: XMLElement, inMainSequence: Bool)] = [(slide, false)]
        while let (element, inherited) = rest.popLast() {
            var inMainSequence = inherited
            if element.localName == "cTn" {
                switch attribute(element, "nodeType") {
                case "mainSeq": inMainSequence = true
                case "clickEffect" where inMainSequence: count += 1
                default: break
                }
            }
            var next = children(element)
            // The same content twice, for newer and older readers: count one of them.
            if element.localName == "AlternateContent" {
                let branch = next.first { $0.localName == "Choice" } ?? next.first { $0.localName == "Fallback" }
                next = branch.map { [$0] } ?? []
            }
            for child in next { rest.append((child, inMainSequence)) }
        }
        return count
    }
}
