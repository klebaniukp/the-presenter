// No command here shows a window, sends an Apple Event or needs a permission.
import AppKit
import ColorSync
import OutputWindowKit

/// `runs/` next to Package.swift, wherever the tool is started from.
let runs = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "runs", directoryHint: .isDirectory)

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

/// The active displays, and mirrored ones, which are not all "active". A sleeping display is left
/// out, so it does not count as a second display to put Terminal on.
func connectedDisplays() -> [Display]? {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
    return ids.prefix(Int(count))
        .filter { CGDisplayIsActive($0) != 0 || CGDisplayIsInMirrorSet($0) != 0 }
        .map { id in
            let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            return Display(
                id: id, uuid: uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "",
                bounds: CGDisplayBounds(id), mirrored: CGDisplayIsInMirrorSet(id) != 0)
        }
}

@MainActor
func listDisplays() -> Int32 {
    // Without the application object, `screensHaveSeparateSpaces` answers false.
    _ = NSApplication.shared
    guard let displays = connectedDisplays() else {
        printError("could not read the display list")
        return 1
    }
    let screenNumber = NSDeviceDescriptionKey("NSScreenNumber")
    print("separate Spaces: \(NSScreen.screensHaveSeparateSpaces ? "on" : "off")")
    for (index, display) in displays.enumerated() {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[screenNumber] as? NSNumber)?.uint32Value == display.id
        }
        let mode = CGDisplayCopyDisplayMode(display.id)
        let rate = mode?.refreshRate ?? 0
        let hertz = rate > 0 ? Int(rate.rounded()) : screen?.maximumFramesPerSecond ?? 0
        let bounds = display.bounds
        print([
            "D\(index + 1)", display.uuid, "\"\(screen?.localizedName ?? "unknown")\"",
            "bounds \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))x\(Int(bounds.height))",
            "pixels \(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0)",
            "\(hertz) Hz",
            "built-in \(CGDisplayIsBuiltin(display.id) != 0 ? "yes" : "no")",
            "main \(CGDisplayIsMain(display.id) != 0 ? "yes" : "no")",
            "mirrored \(display.mirrored ? "yes" : "no")",
        ].joined(separator: "  "))
    }
    return 0
}

@MainActor
func run(_ command: Command) throws -> Int32 {
    switch command {
    case .help:
        print(usage)
    case .displays:
        return listDisplays()
    case .note(let row, let yes, let text, let judged, let space):
        let record: Record
        do {
            record = try ownerNote(
                row: row, run: judged, yes: yes, space: space, text: text,
                records: try RunLog.read(directory: runs).records)
        } catch NoteRefusal.noRun {
            printError("row \(row) has no run yet: measure first, then note")
            return 1
        } catch NoteRefusal.unknownRun {
            printError("row \(row) has no run with that id")
            return 1
        }
        try RunLog(directory: runs, command: "note").append(record)
        let condition = record.condition.name.isEmpty ? "none" : record.condition.name
        let level = record.condition.level.map { " @\($0)" } ?? ""
        print("noted row \(row), condition \(condition)\(level), run \(record.run): \(yes ? "yes" : "no")")
    case .table:
        let (records, unreadableLines) = try RunLog.read(directory: runs)
        print(resultsTable(records), terminator: "")
        if unreadableLines > 0 { printError("\(unreadableLines) unreadable log lines were skipped") }
    }
    return 0
}

do {
    let command = try parseArguments(Array(CommandLine.arguments.dropFirst()))
    exit(try run(command))
} catch let error as UsageError {
    printError("\(error.message)\n\(usage)")
    exit(2)
} catch {
    printError("\(error)")
    exit(1)
}
